import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/photo_files.dart';
import 'package:schritt/data/plants.dart';
import 'package:schritt/features/plants/plants.dart';
import 'package:schritt/features/plants/plants_screen.dart';
import 'package:schritt/features/shell/camera_screen.dart';
import 'package:schritt/features/wake/lens.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/sync/account.dart';
import 'package:schritt/sync/api.dart' show ApiClient;
import 'package:schritt/theme.dart';

import 'ai_server.dart';
import 'fakes.dart';
import 'keystore.dart';
import 'pictures.dart';

const looking = 'Kriegich schaut sich das Foto an …';
const byHand = 'Von Hand geht es trotzdem.';
const byChip = 'Du kannst auch oben antippen, was du siehst.';
const choose = 'Das könnte sie sein. Tipp an, was stimmt.';
const three = {
  'species': [
    {
      'name': 'Flamingoblume',
      'botanical': 'Anthurium andraeanum',
      'light': 'hell, keine direkte Sonne',
      'water': 'viel',
      'summer_days': 4,
      'winter_days': 9,
    },
    {
      'name': 'Einblatt',
      'botanical': 'Spathiphyllum',
      'light': 'sonnig',
      'water': 'viel',
      'summer_days': 3,
      'winter_days': 3,
    },
    {'name': 'Zyperngras'},
  ],
  'checks': <Object?>[],
};
const wrong = {
  'species': <Object?>[],
  'checks': ['Fühl die Erde: Ist sie nass, war es zu viel Wasser.', 'Schau unter die Blätter, ob dort Tiere sitzen.'],
};

final bigText = CustomMinimumContrastGuideline(
  finder: find.byWidgetPredicate((w) => w is Text && (w.style?.fontSize ?? 16) > 13 && w.style?.color != Colors.white),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final kinds = PlantKinds.read(File('assets/plants/de.json').readAsStringSync());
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
    dir = Directory.systemTemp.createTempSync('schritt_pflanzen_ki_');
    db = await bareDb(dir: dir);
    await db.savePrefs(SettingsCompanion(timeZone: Value(noonZone()), plantsOn: const Value(true)));
    await db.notePlantTold();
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
  Future<String> add(String name, {bool shot = false}) async {
    final kind = kinds.named(name);
    return db.addPlant(
      PlantsCompanion(
        name: Value(name),
        species: Value(kind?.name),
        light: Value(kind?.light ?? ''),
        summerDays: Value(kind?.summer ?? 7),
        winterDays: Value(kind?.winter ?? 14),
        photo: Value(shot ? await PhotoFiles(dir).save(plantPhotos, photo) : null),
        addedDay: Value(day),
      ),
      watered: day,
    );
  }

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
        home: PlantsScreen(
          db: db,
          kit: PhotoKit(waker: FakeWaker(), lens: PhotoLens.new),
          ai: withServer ? (account: Account(api, pauses: const []), api: api) : null,
          onHelp: () {},
          kinds: () async => kinds,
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

  Future<void> release(WidgetTester tester) async {
    await until(
      tester,
      () => seen(find.byType(Shutter)) && tester.widget<Shutter>(find.byType(Shutter)).onPressed != null,
    );
    await tester.tap(find.byType(Shutter));
    await until(tester, () => !seen(find.byType(Shutter)), 'Kamera zu');
  }

  final identify = find.widgetWithText(OutlinedButton, 'Mit Foto bestimmen');
  final trouble = find.widgetWithText(OutlinedButton, 'Was fehlt der Pflanze?');
  final stop = find.widgetWithText(OutlinedButton, 'Abbrechen');
  final save = find.widgetWithText(FilledButton, 'Speichern');
  final nameField = find.byType(TextField).first;
  // die Vorschläge stehen über den Chips der Liste
  Finder guess(String name) => find.widgetWithText(ChoiceChip, name).first;
  String typed(WidgetTester tester) => tester.widget<TextField>(nameField).controller!.text;

  Future<void> openNew(WidgetTester tester) => tap(tester, find.text('Pflanze'));
  Future<void> openEditor(WidgetTester tester) => tap(tester, find.text('Ändern'));

  // tippen, auslösen, bis der Server gefragt ist
  Future<void> ask(WidgetTester tester, Finder button, {bool shot = true}) async {
    final before = server.asked.length;
    await tap(tester, button);
    if (shot) await release(tester);
    await until(tester, () => server.asked.length > before, 'gefragt');
    await settle(tester);
  }

  Future<List<Plant>> plants(WidgetTester tester) => read(tester, db.livePlants);
  List<String> files() => [
    for (final f in dir.listSync(recursive: true))
      if (f is File && f.path.endsWith('.jpg')) f.path.substring(dir.path.length + 1),
  ];

  // so weit, dass die Zeile mit der Frage abgebaut würde, und wieder zurück
  Future<void> awayAndBack(WidgetTester tester, Finder there, {bool up = false}) async {
    final list = find.byType(Scrollable).first;
    for (final by in up ? [3000.0, -3000.0] : [-3000.0, 3000.0]) {
      for (var i = 0; i < 4; i++) {
        await tester.drag(list, Offset(0, by), warnIfMissed: false);
        await settle(tester);
      }
      if ((by < 0) != up) expect(there, findsNothing, reason: 'weggescrollt');
    }
  }

  // jede Störung mit dem Satz, der dann dasteht
  final hitches = <String, (FutureOr<http.Response> Function(), String)>{
    'kein Netz': (
      () => throw http.ClientException('weg'),
      'Gerade kein Netz, oder dein Server ist nicht zu erreichen.',
    ),
    'der Proxy antwortet': (() => http.Response('<html>', 502), 'Dein Server antwortet gerade nicht richtig.'),
    'fremdes JSON': (() => AiServer.reply({'species': 7}), 'Dein Server antwortet gerade nicht richtig.'),
    'ai_busy': (
      () => AiServer.reply({'error': 'ai_busy'}, 503),
      'Gerade ist zu viel los. Versuch es in ein paar Minuten noch mal.',
    ),
  };

  group('Mit Foto bestimmen', () {
    setUp(() => server.says(three));

    testWidgets('die Auswahl füllt Name, Licht und Abstand und nennt den Wasserbedarf', (tester) async {
      await open(tester);
      await openNew(tester);
      await ask(tester, identify);
      expect(server.asked.single.url.path, '/v1/ai/plant');
      expect(server.body.keys, ['image', 'mode']);
      expect(server.body['mode'], 'identify');
      final sent = latin1.decode(base64Decode(server.body['image']! as String));
      expect([
        for (final trace in ['Exif', place, taken]) sent.contains(trace),
      ], everyElement(isFalse));
      expect(find.text(choose), findsOneWidget);
      expect(typed(tester), '', reason: 'erst Mikas Tipp trägt etwas ein');
      expect(identify, findsNothing);
      expect(find.text('Oder aus der Liste:'), findsOneWidget);

      await tap(tester, guess('Flamingoblume'));
      expect(find.text('Monstera'), findsNothing, reason: 'die Liste weicht der Auswahl');
      expect(typed(tester), 'Flamingoblume');
      expect(
        find.text(
          'Anthurium andraeanum. Wasserbedarf: viel. Gießen im Sommer etwa alle 4 Tage, im Winter etwa alle 9 Tage. '
          'Steht gern hell, keine direkte Sonne. Diese Angaben sind geschätzt.',
        ),
        findsOneWidget,
      );
      expect(find.text('Ob sie giftig ist, ist nicht belegt.'), findsOneWidget);
      await tap(tester, save);
      final p = (await plants(tester)).single;
      expect(
        (p.name, p.species, p.light, p.water, p.summerDays, p.winterDays),
        ('Flamingoblume', null, 'hell, keine direkte Sonne', 'viel', 4, 9),
      );
      expect(files(), [p.photo]);

      // das Licht vom Foto übersteht späteres Ändern
      await openEditor(tester);
      await tester.enterText(nameField, 'Flamingo');
      await tap(tester, save);
      final renamed = (await plants(tester)).single;
      expect((renamed.light, renamed.water), ('hell, keine direkte Sonne', 'viel'));
      expect(find.textContaining('Wasserbedarf: viel.'), findsOneWidget);
    });

    testWidgets('was die Liste kennt, gilt vor der KI, mit dem Satz zur Giftigkeit', (tester) async {
      await open(tester);
      await openNew(tester);
      await ask(tester, identify);
      await tap(tester, guess('Einblatt'));
      expect(find.text('Giftig für Katzen, Hunde und Menschen.'), findsOneWidget);
      await tap(tester, save);
      final p = (await plants(tester)).single;
      expect(
        (p.name, p.species, p.light, p.summerDays, p.winterDays),
        ('Einblatt', 'Einblatt', 'hell bis halbschattig', 5, 8),
      );
    });

    testWidgets('eigener Name und eigene Tage bleiben, auch die Art hängt nicht am Namen', (tester) async {
      await open(tester);
      await openNew(tester);
      await tester.enterText(nameField, 'Fensterpflanze');
      await tap(tester, find.text('Wie oft gießen'));
      await tap(tester, find.byTooltip('Im Sommer seltener'));
      await ask(tester, identify);
      await tap(tester, guess('Einblatt'));
      expect(typed(tester), 'Fensterpflanze');
      expect(find.textContaining('Deine eigenen Tage bleiben.'), findsOneWidget);
      await tap(tester, save);
      var p = (await plants(tester)).single;
      expect((p.name, p.species, p.summerDays, p.winterDays), ('Fensterpflanze', 'Einblatt', 8, 8));
      await openEditor(tester);
      await tester.enterText(nameField, 'Fensterpflanze Bad');
      await tap(tester, save);
      p = (await plants(tester)).single;
      expect((p.name, p.species), ('Fensterpflanze Bad', 'Einblatt'));
    });

    testWidgets('selbst gewählter Wasserbedarf bleibt, ohne Angabe bleibt er leer', (tester) async {
      await open(tester);
      await openNew(tester);
      await tap(tester, find.text('Wie oft gießen'));
      await ask(tester, identify);
      await tap(tester, guess('Zyperngras'));
      expect(find.textContaining('Wasserbedarf: '), findsNothing);
      await tap(tester, find.text('Wenig'));
      await tap(tester, guess('Flamingoblume'));
      expect(find.textContaining('Wasserbedarf: wenig.'), findsOneWidget);
      await tap(tester, save);
      expect((await plants(tester)).single.water, 'wenig');
    });

    testWidgets('noch ein Tipp nimmt die Auswahl zurück, eine andere ersetzt sie', (tester) async {
      await open(tester);
      await openNew(tester);
      await tap(tester, find.text('Kaktus'));
      await tap(tester, find.text('Wie oft gießen'));
      await ask(tester, identify);
      await tap(tester, guess('Flamingoblume'));
      expect(typed(tester), 'Flamingoblume');
      expect(find.text('etwa alle 4 Tage'), findsOneWidget);
      await tap(tester, guess('Zyperngras'));
      expect(typed(tester), 'Zyperngras');
      expect(find.text('etwa alle 7 Tage'), findsOneWidget);
      await tap(tester, guess('Zyperngras'));
      expect(typed(tester), 'Kaktus');
      expect(find.text('etwa alle 14 Tage'), findsOneWidget);
      // tippt Mika danach selbst eine Art, gilt die
      await tap(tester, guess('Flamingoblume'));
      await tester.enterText(nameField, 'Efeu');
      await settle(tester);
      expect(find.textContaining('Anthurium'), findsNothing);
      await tap(tester, save);
      expect((await plants(tester)).single.species, 'Efeu');
    });

    testWidgets('„nicht giftig“ steht nach einem Foto nie ohne Art und Vorbehalt, auch auf der Karte', (tester) async {
      const maybe =
          'Stimmt die Art Calathea, ist sie laut Quelle nicht giftig für Katzen, Hunde und Menschen. '
          'Ein Foto kann täuschen.';
      const open3 = 'Ob sie giftig ist, ist nicht belegt.';
      server.says({
        'species': [
          {'name': 'Calathea'},
        ],
        'checks': <Object?>[],
      });
      await open(tester);
      await openNew(tester);
      await tester.enterText(nameField, 'Calathea Bad');
      await ask(tester, identify);
      await tap(tester, guess('Calathea'));
      expect(find.textContaining(maybe), findsOneWidget);
      await tap(tester, save);
      expect(find.textContaining(maybe), findsOneWidget);

      Future<void> rename(String to) async {
        await openEditor(tester);
        await tester.enterText(nameField, to);
        await tap(tester, save);
      }

      await rename('Calathea Küche');
      expect(find.textContaining(maybe), findsOneWidget);
      for (final other in ['Fensterpflanze', 'Dieffenbachie', 'Grünlilie im Bad']) {
        await rename(other);
        expect(find.textContaining(open3), findsOneWidget, reason: other);
        expect(find.textContaining('nicht giftig'), findsNothing, reason: other);
      }
      await rename('Efeu im Bad');
      expect(find.textContaining('Giftig für Katzen, Hunde und Menschen.'), findsOneWidget);
      await rename('Grünlilie');
      expect(find.textContaining('Laut Quelle nicht giftig für Katzen, Hunde und Menschen.'), findsOneWidget);
      expect((await plants(tester)).single.species, 'Grünlilie');
    });

    testWidgets('passt der Name nicht zur Art, steht gleich „nicht belegt“ da, nicht erst nach dem Umbenennen', (
      tester,
    ) async {
      server.says({
        'species': [
          {'name': 'Calathea'},
        ],
        'checks': <Object?>[],
      });
      await open(tester);
      await openNew(tester);
      await tester.enterText(nameField, 'Dieffenbachie');
      await ask(tester, identify);
      await tap(tester, guess('Calathea'));
      expect(typed(tester), 'Dieffenbachie');
      expect(find.text('Ob sie giftig ist, ist nicht belegt.'), findsOneWidget);
      expect(find.textContaining('nicht giftig'), findsNothing);
      await tap(tester, save);
      expect(find.textContaining('Ob sie giftig ist, ist nicht belegt.'), findsOneWidget);
      expect(find.textContaining('nicht giftig'), findsNothing);
    });

    testWidgets('kaputte Angabe zum Foto: Karte und Editor gehen auf, „nicht giftig“ steht nirgends', (tester) async {
      for (final broken in ['{', '[]', '{"name":3}', 'null']) {
        await tester.runAsync(() async {
          for (final p in await db.livePlants()) {
            await db.dropPlant(p.id);
          }
          final id = await add('Calathea');
          await db.changePlant(id, PlantsCompanion(fromPhoto: Value(broken)), day);
        });
        await open(tester);
        expect(find.textContaining('Ob sie giftig ist, ist nicht belegt.'), findsOneWidget, reason: broken);
        await openEditor(tester);
        expect(find.text('Ob sie giftig ist, ist nicht belegt.'), findsOneWidget, reason: broken);
        expect(find.textContaining('nicht giftig'), findsNothing, reason: broken);
      }
    });

    testWidgets('kaputte Angabe zum Foto: eine Warnung bleibt, auch nach dem Speichern', (tester) async {
      await tester.runAsync(() async {
        await db.changePlant(await add('Einblatt'), const PlantsCompanion(fromPhoto: Value('{')), day);
      });
      await open(tester);
      await openEditor(tester);
      await tester.enterText(nameField, 'Blauer Topf');
      await tap(tester, save);
      expect(find.textContaining('Giftig für Katzen, Hunde und Menschen.'), findsOneWidget);
    });

    testWidgets('der Satz zum Foto und die Giftigkeit haben eigene Knoten, nicht den des Namensfelds', (tester) async {
      server.says({'error': 'ai_unreadable'}, 422);
      await open(tester);
      await openNew(tester);
      await tester.enterText(nameField, 'Efeu');
      await ask(tester, identify);
      const said = 'Auf dem Foto war keine Art zu erkennen. Versuch es mit einem anderen. $byHand';
      final line = tester.getSemantics(find.text(said));
      expect(line.label, said);
      expect(line.flagsCollection.isLiveRegion, isTrue);
      // Android gibt bei Feldern nur Wert und Hinweis weiter, ein Satz im selben Knoten ginge verloren
      expect(line.flagsCollection.isTextField, isFalse);
      expect(
        tester.getSemantics(find.text('Giftig für Katzen, Hunde und Menschen.')).flagsCollection.isTextField,
        isFalse,
      );
    });

    testWidgets('eine Warnung vom Foto bleibt, auch unter ganz anderem Namen', (tester) async {
      await open(tester);
      await openNew(tester);
      await ask(tester, identify);
      await tap(tester, guess('Einblatt'));
      await tester.enterText(nameField, 'Blauer Topf');
      await tap(tester, save);
      expect(find.textContaining('Giftig für Katzen, Hunde und Menschen.'), findsOneWidget);
      await openEditor(tester);
      await tester.enterText(nameField, 'Grünlilie im Bad');
      await tap(tester, save);
      expect(find.textContaining('Giftig für Katzen, Hunde und Menschen.'), findsOneWidget);
      expect(find.textContaining('nicht giftig'), findsNothing);
    });

    testWidgets('Tage vom Foto sind keine eigenen, eine neue Art bringt ihre mit', (tester) async {
      await open(tester);
      await openNew(tester);
      await ask(tester, identify);
      await tap(tester, guess('Flamingoblume'));
      await tap(tester, save);
      await openEditor(tester);
      await ask(tester, identify, shot: false);
      await tap(tester, guess('Einblatt'));
      expect(find.textContaining('im Sommer etwa alle 5 Tage, im Winter etwa alle 8 Tage'), findsOneWidget);
      expect(find.textContaining('bleiben'), findsNothing);
      await tap(tester, guess('Einblatt'));
      await tester.enterText(nameField, 'Kaktus');
      await tap(tester, save);
      final p = (await plants(tester)).single;
      expect((p.species, p.summerDays, p.winterDays), ('Kaktus', 14, 42));
    });

    testWidgets('„Neues Foto“ nimmt die Auswahl zum alten zurück', (tester) async {
      await open(tester);
      await openNew(tester);
      await ask(tester, identify);
      await tap(tester, guess('Flamingoblume'));
      await tap(tester, find.text('Neues Foto'));
      await release(tester);
      await settle(tester);
      expect(typed(tester), '');
      expect(find.textContaining('Anthurium'), findsNothing);
      expect(find.text('Monstera'), findsOneWidget);
      expect(identify, findsOneWidget);
    });

    testWidgets('unlesbar: der nächste Tipp macht ein neues Foto', (tester) async {
      server.says({'error': 'ai_unreadable'}, 422);
      await open(tester);
      await openNew(tester);
      await ask(tester, identify);
      expect(find.textContaining('Versuch es mit einem anderen.'), findsOneWidget);
      await tap(tester, identify);
      expect(find.byType(Shutter), findsOneWidget);
      expect(server.asked, hasLength(1));
    });

    testWidgets('fehlt die Fotodatei, sagt ein Satz das, der nächste Tipp macht ein neues', (tester) async {
      await tester.runAsync(() => add('Fensterpflanze', shot: true));
      for (final path in files()) {
        File('${dir.path}/$path').deleteSync();
      }
      await open(tester);
      await openEditor(tester);
      await tap(tester, identify);
      await until(tester, () => seen(find.text('Das Foto ist nicht mehr da. Mach ein neues. $byHand')));
      await ask(tester, identify);
      expect(find.text(choose), findsOneWidget);
      expect(server.asked, hasLength(1));
    });

    testWidgets('eine vorhandene Pflanze: ihr Foto genügt, „Speichern“ nimmt die neue Art, Rückgängig', (tester) async {
      await tester.runAsync(() => add('Fensterpflanze', shot: true));
      await open(tester);
      await openEditor(tester);
      await ask(tester, identify, shot: false);
      await tap(tester, guess('Einblatt'));
      await tap(tester, save);
      var p = (await plants(tester)).single;
      expect((p.name, p.species, p.summerDays, p.winterDays), ('Fensterpflanze', 'Einblatt', 5, 8));
      await tap(tester, find.text('Rückgängig'));
      p = (await plants(tester)).single;
      expect((p.species, p.summerDays, p.winterDays), (null, 7, 14));
    });

    testWidgets('keine Pflanze erkannt: ein Satz, das nächste Mal ein neues Foto, von Hand geht es', (tester) async {
      server.says({'species': <Object?>[], 'checks': <Object?>[]});
      await open(tester);
      await openNew(tester);
      await ask(tester, identify);
      const none = 'Auf dem Foto war keine Art zu erkennen. Versuch es mit einem anderen. $byHand';
      expect(find.text(none), findsOneWidget);
      server.says(three);
      await ask(tester, identify);
      expect(find.text(choose), findsOneWidget);
      expect(server.asked, hasLength(2));
      await tap(tester, guess('Einblatt'));
      await tap(tester, save);
      expect(files(), [(await plants(tester)).single.photo], reason: 'das erste Foto ist weg');
    });

    for (final MapEntry(key: name, value: (answer, text)) in hitches.entries) {
      testWidgets('$name: ein ruhiger Satz, dasselbe Foto geht noch mal, Speichern geht', (tester) async {
        server.answer = answer;
        await open(tester);
        await openNew(tester);
        await ask(tester, identify);
        await until(tester, () => seen(find.text('$text $byHand')));
        server.says(three);
        await ask(tester, identify, shot: false);
        expect(find.text(choose), findsOneWidget);
        await tester.enterText(nameField, 'Fensterpflanze');
        await tap(tester, save);
        expect(await plants(tester), hasLength(1));
      });
    }

    testWidgets('abgemeldet: der Satz nennt die Einstellungen, der Knopf geht weg', (tester) async {
      server.answer = () => AiServer.reply({'error': 'unauthorized'}, 401);
      server.refused = () => AiServer.reply({'error': 'refresh_invalid'}, 401);
      await open(tester);
      await openNew(tester);
      await tap(tester, identify);
      await release(tester);
      await until(tester, () => seen(find.textContaining('in den Einstellungen unter „Server“. $byHand')));
      expect(identify, findsNothing);
      expect(find.text('Neues Foto'), findsOneWidget);
    });

    testWidgets('Abbrechen gilt sofort, eine späte Antwort ändert nichts', (tester) async {
      final held = Completer<http.Response>();
      server.answer = () => held.future;
      await open(tester);
      await openNew(tester);
      await ask(tester, identify);
      expect(find.text(looking), findsOneWidget);
      await tap(tester, stop);
      expect(find.text(looking), findsNothing);
      held.complete(AiServer.reply(three));
      await settle(tester);
      expect(find.text('Flamingoblume'), findsNothing);
      expect(identify, findsOneWidget);
    });

    testWidgets('ein neues Foto bricht die Frage zum alten ab', (tester) async {
      final held = Completer<http.Response>();
      server.answer = () => held.future;
      await open(tester);
      await openNew(tester);
      await ask(tester, identify);
      await tap(tester, find.text('Neues Foto'));
      await release(tester);
      held.complete(AiServer.reply(three));
      await settle(tester);
      expect(find.text('Flamingoblume'), findsNothing);
      expect(identify, findsOneWidget);
      expect(server.asked, hasLength(1));
    });

    testWidgets('Doppeltipp fragt nur einmal, Kamera zu fragt gar nicht', (tester) async {
      await open(tester);
      await openNew(tester);
      await tester.tap(identify);
      await tester.tap(identify, warnIfMissed: false);
      await settle(tester);
      expect(find.byType(Shutter), findsOneWidget);
      await tap(tester, find.text('Ohne Foto weiter'));
      expect(find.byType(Shutter), findsNothing);
      expect(server.asked, isEmpty);
      expect(find.text(looking), findsNothing);

      await tap(tester, identify);
      await release(tester);
      await until(tester, () => seen(find.text(choose)));
      expect(server.asked, hasLength(1));
      expect(files(), hasLength(1));
    });

    testWidgets('scrollen beim Warten bricht nicht ab und schickt nichts noch einmal', (tester) async {
      final held = Completer<http.Response>();
      server.answer = () => held.future;
      await open(tester, height: 640);
      await openNew(tester);
      await ask(tester, identify);
      await awayAndBack(tester, find.text('Welche Pflanze?'));
      expect(find.text(looking), findsOneWidget);
      held.complete(AiServer.reply(three));
      await until(tester, () => seen(find.text(choose)));
      await awayAndBack(tester, find.text('Welche Pflanze?'));
      expect(find.text(choose), findsOneWidget);
      expect(server.asked, hasLength(1));
    });

    testWidgets('nach „Abbrechen“ schickt Zurückscrollen nichts von selbst', (tester) async {
      final held = Completer<http.Response>();
      server.answer = () => held.future;
      await open(tester, height: 640);
      await openNew(tester);
      await ask(tester, identify);
      await tap(tester, stop);
      await awayAndBack(tester, find.text('Welche Pflanze?'));
      expect(identify, findsOneWidget);
      expect(server.asked, hasLength(1));
      held.complete(AiServer.reply(three));
      await settle(tester);
    });

    testWidgets('beim ersten Mal steht da, was verschickt wird; zugemacht geht nichts raus', (tester) async {
      await tester.runAsync(() => db.delete(db.hintsDismissed).go());
      await open(tester);
      await openNew(tester);
      await tap(tester, identify);
      expect(find.text('Was verschickt wird'), findsOneWidget);
      expect(find.text('Am besten ist nur die Pflanze im Bild, kein Mensch.'), findsOneWidget);
      await takePicture(tester, 'pflanze_ki_hinweis');
      await tester.tapAt(const Offset(180, 20));
      await settle(tester);
      expect(find.byType(Shutter), findsNothing);
      expect(server.asked, isEmpty);
      expect(await read(tester, db.plantTold), isFalse);

      await tap(tester, identify);
      await tap(tester, find.text('Weiter'));
      await release(tester);
      await until(tester, () => seen(find.text(choose)));
      expect(await read(tester, db.plantTold), isTrue);
    });

    testWidgets('verworfen: Foto und Pflanze sind weg', (tester) async {
      await open(tester);
      await openNew(tester);
      await ask(tester, identify);
      await tap(tester, guess('Einblatt'));
      await tester.binding.handlePopRoute();
      await settle(tester);
      await tap(tester, find.text('Verwerfen'));
      expect(await plants(tester), isEmpty);
      await until(tester, () => files().isEmpty, 'Foto weg');
    });
  });

  group('Was fehlt der Pflanze?', () {
    setUp(() => server.says(wrong));

    testWidgets('nimmt ein neues Foto und nennt, was es sein könnte', (tester) async {
      await tester.runAsync(() => add('Monstera', shot: true));
      await open(tester);
      await openEditor(tester);
      await ask(tester, trouble);
      expect(server.body['mode'], 'trouble');
      expect(find.text('Könnte sein:'), findsOneWidget);
      for (final check in wrong['checks']!) {
        expect(find.text(check as String), findsOneWidget);
      }
      expect(trouble, findsNothing);
      await tap(tester, save);
      expect(files(), hasLength(2), reason: 'das alte bleibt zum Vergleichen');
    });

    testWidgets('mehr als drei Punkte zeigt sie nicht, keiner heißt: oben antippen', (tester) async {
      await tester.runAsync(() => add('Monstera'));
      await open(tester);
      await openEditor(tester);
      server.says({'species': <Object?>[], 'checks': <Object?>[]});
      await ask(tester, trouble);
      expect(find.text('Auf dem Foto war nichts Genaues zu erkennen. $byChip'), findsOneWidget);
      server.says({
        'species': <Object?>[],
        'checks': ['Eins.', 'Zwei.', 'Drei.', 'Vier.'],
      });
      await ask(tester, trouble);
      expect(find.text('Drei.'), findsOneWidget);
      expect(find.text('Vier.'), findsNothing);
    });

    testWidgets('kein Netz: der Satz verweist auf die Chips', (tester) async {
      server.answer = () => throw http.ClientException('weg');
      await tester.runAsync(() => add('Monstera'));
      await open(tester);
      await openEditor(tester);
      await ask(tester, trouble);
      expect(find.text('Gerade kein Netz, oder dein Server ist nicht zu erreichen. $byChip'), findsOneWidget);
    });

    testWidgets('scrollen beim Warten bricht nicht ab', (tester) async {
      final held = Completer<http.Response>();
      server.answer = () => held.future;
      await tester.runAsync(() => add('Monstera'));
      await open(tester, scale: 2, height: 740);
      await openEditor(tester);
      await tester.scrollUntilVisible(trouble, 200, scrollable: find.byType(Scrollable).first);
      await ask(tester, trouble);
      await awayAndBack(tester, find.text('Sieht nicht gut aus'), up: true);
      held.complete(AiServer.reply(wrong));
      await tester.scrollUntilVisible(
        find.text('Sieht nicht gut aus'),
        -200,
        scrollable: find.byType(Scrollable).first,
      );
      await until(tester, () => seen(find.text('Könnte sein:')));
      expect(server.asked, hasLength(1));
    });
  });

  testWidgets('ohne Server und ohne Anmeldung bleibt alles wie bisher', (tester) async {
    await tester.runAsync(() => add('Monstera'));
    for (final withServer in [false, true]) {
      if (withServer) store.entries.remove('sync_refresh');
      await open(tester, withServer: withServer);
      await openEditor(tester);
      expect(find.text('Foto machen'), findsOneWidget);
      expect(identify, findsNothing);
      expect(trouble, findsNothing);
    }
    expect(server.asked, isEmpty);
  });

  for (final (name, scale, look) in [
    ('hell', 1.0, Brightness.light),
    ('dunkel', 1.0, Brightness.dark),
    ('200', 2.0, Brightness.light),
  ]) {
    testWidgets('$name: nichts läuft über, Kontrast und Tippflächen stimmen', (tester) async {
      Future<void> fits(String what) async {
        expect(tester.takeException(), isNull, reason: what);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(bigText));
        await takePicture(tester, 'pflanze_ki_${what}_$name');
      }

      server.says(three);
      await tester.runAsync(() => add('Monstera'));
      await open(tester, scale: scale, look: look, height: scale == 2 ? 4600 : 1900);
      await openNew(tester);
      await fits('leer');
      final held = Completer<http.Response>();
      server.answer = () => held.future;
      await ask(tester, identify);
      await fits('wartet');
      held.complete(AiServer.reply(three));
      await until(tester, () => seen(find.text(choose)));
      await fits('zur_wahl');
      await tap(tester, guess('Einblatt'));
      await fits('gewaehlt');
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        for (final (name, species, water) in [
          ('Calathea Bad', 'Calathea', 'viel'),
          ('Fensterbrett', 'Zyperngras', 'viel'),
        ]) {
          final kind = kinds.named(species);
          await db.addPlant(
            PlantsCompanion(
              name: Value(name),
              species: Value(kind?.name),
              light: Value(kind?.light ?? 'sonnig'),
              water: Value(water),
              fromPhoto: Value(PlantGuess(name: species, kind: kind).toJson()),
              addedDay: Value(day),
            ),
            watered: day,
          );
        }
      });
      await open(tester, scale: scale, look: look, height: scale == 2 ? 4600 : 1900);
      expect(find.textContaining('Stimmt die Art Calathea'), findsOneWidget);
      expect(
        find.textContaining('Steht gern sonnig. Wasserbedarf: viel. Diese Angaben sind geschätzt.'),
        findsOneWidget,
      );
      await fits('karte');
      await open(tester, scale: scale, look: look, height: scale == 2 ? 4600 : 1900);
      await tap(tester, find.text('Ändern').first);
      server.says(wrong);
      await ask(tester, trouble);
      await fits('fehlt');
    });
  }
}
