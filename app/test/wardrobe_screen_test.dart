import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/wardrobe.dart';
import 'package:schritt/features/shell/camera_screen.dart';
import 'package:schritt/features/shell/editor_page.dart';
import 'package:schritt/features/today/today.dart' show daysBefore;
import 'package:schritt/features/wake/lens.dart';
import 'package:schritt/features/wardrobe/cloth_editor.dart';
import 'package:schritt/features/wardrobe/combine_screen.dart';
import 'package:schritt/features/wardrobe/cut_outs.dart';
import 'package:schritt/features/wardrobe/outfit_picture.dart';
import 'package:schritt/features/wardrobe/wardrobe.dart';
import 'package:schritt/features/wardrobe/wardrobe_screen.dart';
import 'package:schritt/src/rust/api/wardrobe.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/sync/account.dart';
import 'package:schritt/sync/api.dart' show ApiClient;
import 'package:schritt/theme.dart';
import 'package:schritt/weather/weather.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';

// mit echter Schrift misst sie bei 13 dp nur die Kantenglättung, inkSoft prüft theme_test; der Kopf ist ein Foto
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

class _SlowAccount extends Account {
  _SlowAccount(super.api);

  final known = Completer<bool>();

  @override
  Future<bool> signedIn() => known.future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  late Directory dir;
  late String day;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    lensCloser.forget();
    dir = Directory.systemTemp.createTempSync('schritt_schrank_');
    db = await bareDb(dir: dir);
    await db.savePrefs(SettingsCompanion(timeZone: Value(noonZone()), wardrobeOn: const Value(true)));
    day = await db.today();
  });
  tearDown(() async {
    await db.close();
    dir.deleteSync(recursive: true);
  });

  Future<String> add(String name, {Tone? tone, Care? care, bool many = false}) => db.addCloth(
    clothFrom(
      clothIdea(name) ?? ownCloth(name, ClothPart.top),
      today: day,
    ).copyWith(tone: Value(tone), care: Value(care), many: Value(many)),
  );

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  // hinter der Seite her, die selbst gerade lädt
  Future<T> read<T>(WidgetTester tester, Future<T> Function() from) async {
    late T got;
    await tester.runAsync(() async => got = await from());
    return got;
  }

  Future<void> open(
    WidgetTester tester, {
    DaySky? sky,
    Weather? weather,
    double scale = 1,
    Brightness look = Brightness.light,
    Size size = const Size(360, 2600),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: buildTheme(look),
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: WardrobeScreen(
          db: db,
          kit: PhotoKit(waker: FakeWaker(), lens: FakeLens.new, shrink: (jpeg, _) async => jpeg),
          weather: weather,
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

  Future<void> full(WidgetTester tester, String table, String on) => tester.runAsync(
    () => db.customStatement("CREATE TRIGGER voll BEFORE $on ON $table BEGIN SELECT RAISE(ABORT, 'voll'); END"),
  );
  Future<void> space(WidgetTester tester) => tester.runAsync(() => db.customStatement('DROP TRIGGER voll'));

  const cool = (max: 12.0, min: 6.0, rain: false);
  const warm = (max: 25.0, min: 15.0, rain: false);

  final tiles = find.byWidgetPredicate((w) => w is Semantics && (w.properties.label ?? '').startsWith('Outfit: '));

  Future<void> have(WidgetTester tester, List<String> names) => tester.runAsync(() async {
    for (final name in names) {
      await add(name);
    }
  });

  Future<Set<String>> worn(WidgetTester tester) async {
    final names = {for (final c in await read(tester, db.liveClothes)) c.id: c.name};
    return {for (final e in await read(tester, db.clothEvents)) names[e.clothId]!};
  }

  Future<void> show(WidgetTester tester, String view) =>
      tap(tester, find.descendant(of: find.byWidgetPredicate((w) => w is SegmentedButton), matching: find.text(view)));

  // „Sachen“ und das Blatt eines Teils baut clothes_view.dart
  Future<bool> openCloth(WidgetTester tester, String name) async {
    await show(tester, 'Sachen');
    if (find.text(name).evaluate().isEmpty) {
      markTestSkipped('„Sachen“ zeigt noch keine Kacheln');
      return false;
    }
    await tap(tester, find.text(name));
    return true;
  }

  group('Heute', () {
    testWidgets('leer: es geht mit „Sachen“ los, ein Tipp legt eine Sache an', (tester) async {
      await open(tester);
      expect(find.text(wardrobeEmpty), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Sache'), findsOneWidget);
      expect(find.bySemanticsLabel('Sache eintragen'), findsOneWidget);
      await takePicture(tester, 'schrank_leer');
      await tap(tester, find.text('Sache'));
      await tap(tester, find.text('Hose oder Rock'));
      await tap(tester, find.text('Jeans'));
      final jeans = (await read(tester, db.liveClothes)).single;
      expect((jeans.name, jeans.part, jeans.wears), ('Jeans', ClothPart.bottom, 5));
      expect(find.text('Eingetragen: Jeans'), findsOneWidget);
      final told = tester.getSemantics(find.text('Eingetragen: Jeans'));
      expect((told.label, told.flagsCollection.isTextField), ('Eingetragen: Jeans', false));
      expect(find.text('Foto machen'), findsOneWidget);
      await takePicture(tester, 'schrank_neu');
      await tap(tester, find.text('Fertig'));
      expect(find.widgetWithText(OutlinedButton, 'Sache'), findsOneWidget);
    });

    testWidgets('leerer Schrank unter „Heute“: ein Satz, „Sache“ führt zum Eintragen', (tester) async {
      await open(tester, sky: cool);
      await show(tester, 'Heute');
      expect(find.text(nothingOwned), findsOneWidget);
      expect(find.text('Selbst kombinieren'), findsNothing);
      await tap(tester, find.widgetWithText(FilledButton, 'Sache'));
      expect(find.text('Hose oder Rock'), findsOneWidget);
    });

    testWidgets('lädt: erst nur Kopf und Kopfzeile, nach 400 ms ein Satz', (tester) async {
      await have(tester, ['T-Shirt', 'Shorts']);
      final api = ApiClient(Uri.parse('https://sicherung.example/'));
      final slow = _SlowAccount(api);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: WardrobeScreen(
            db: db,
            kit: PhotoKit(waker: FakeWaker(), lens: FakeLens.new, shrink: (jpeg, _) async => jpeg),
            ai: (account: slow, api: api),
            sky: (_) => warm,
          ),
        ),
      );
      const waiting = 'Outfits werden zusammengestellt.';
      expect(find.text('Alltag'), findsOneWidget);
      expect(find.text(waiting), findsNothing);
      await tester.pump(const Duration(milliseconds: 450));
      expect(find.text(waiting), findsOneWidget);
      slow.known.complete(false);
      await settle(tester);
      expect(find.text(waiting), findsNothing);
      expect(tiles, findsOneWidget);
    });

    testWidgets('Laden schlägt fehl: Satz und neuer Versuch', (tester) async {
      await have(tester, ['T-Shirt', 'Shorts']);
      await tester.runAsync(() => db.customStatement('ALTER TABLE cloth_matches RENAME TO weg'));
      await open(tester, sky: warm);
      expect(find.text('Das ließ sich gerade nicht laden. Deine Einträge sind noch da.'), findsOneWidget);
      expect(find.text('Outfits werden zusammengestellt.'), findsNothing);
      await tester.runAsync(() => db.customStatement('ALTER TABLE weg RENAME TO cloth_matches'));
      await tap(tester, find.text('Noch mal versuchen'));
      expect(tiles, findsOneWidget);
    });

    testWidgets('aus: nur der Schalter, an ist alles wieder da', (tester) async {
      await have(tester, ['Jeans']);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(wardrobeOn: Value(false))));
      await open(tester);
      expect([find.text('Sachen'), find.text('Alltag')], everyElement(findsNothing));
      await tap(tester, find.byType(Switch));
      expect(find.text('Sachen'), findsOneWidget);
    });

    testWidgets('ohne Wetter steht die Frage in der Seite, ein Chip bringt die Outfits', (tester) async {
      await have(tester, ['T-Shirt', 'Shorts']);
      await open(tester);
      expect(find.text('2 Sachen'), findsOneWidget);
      expect(find.text('Wie ist es draußen?'), findsOneWidget);
      expect(tiles, findsNothing);
      await takePicture(tester, 'schrank_ohne_wetter');
      await tap(tester, find.text('Warm'));
      expect(find.text('Wie ist es draußen?'), findsNothing);
      expect(tiles, findsOneWidget);
      expect(find.text('Warm'), findsOneWidget);
    });

    testWidgets('das Wetter lässt sich im Blatt ändern', (tester) async {
      await have(tester, ['T-Shirt', 'Shorts', 'Hoodie', 'Jeans', 'Übergangsjacke']);
      await open(tester, sky: warm);
      expect(find.bySemanticsLabel(RegExp('Hoodie')), findsNothing);
      await tap(tester, find.text('Warm'));
      expect(find.text('Wie ist es draußen?'), findsOneWidget);
      await takePicture(tester, 'schrank_wetter');
      await tap(tester, find.text('Kühl'));
      expect(find.text('Wie ist es draußen?'), findsNothing);
      expect(find.bySemanticsLabel(RegExp('Hoodie')), findsOneWidget);
    });

    testWidgets('Hinweis zum Ort nur ohne Ort, „Nein danke“ gilt für immer', (tester) async {
      await have(tester, ['Jeans']);
      final weather = Weather(FakeWeather());
      const hint = 'Mit Ort wählt Kriegich das Wetter selbst.';
      await open(tester, weather: weather);
      expect(find.text(hint), findsOneWidget);
      expect(find.text('Ort eintragen'), findsOneWidget);
      await tap(tester, find.text('Kühl'));
      await tap(tester, find.text('Kühl'));
      expect(find.text(hint), findsOneWidget);
      await tap(tester, find.text('Nein danke'));
      await tap(tester, find.text('Kühl'));
      expect(find.text('Wie ist es draußen?'), findsOneWidget);
      expect(find.text(hint), findsNothing);
      await open(tester, weather: weather);
      expect(find.text(hint), findsNothing);
    });

    testWidgets('eine Kachel je Outfit, TalkBack nennt alles, ein Tipp trägt nichts ein', (tester) async {
      final semantics = tester.ensureSemantics();
      await have(tester, ['Hemd', 'Hoodie', 'Jeans', 'Übergangsjacke', 'Sneaker', 'Stoffhose']);
      await open(tester, sky: cool);
      expect(find.text('12\u00a0°C, kühl'), findsOneWidget);
      expect(find.text('Hemd, Jeans'), findsOneWidget);
      final tile = find.bySemanticsLabel('Outfit: Hemd, Jeans, Hoodie, Übergangsjacke, Sneaker.');
      expect(tester.getSemantics(tile).flagsCollection.isButton, isTrue);
      expect(tiles, findsNWidgets(2));
      // zwei nebeneinander
      expect(tester.getTopLeft(tiles.first).dy, tester.getTopLeft(tiles.last).dy);
      await tap(tester, find.text('Hemd, Jeans'));
      expect(find.text('Hemd, Hoodie, Jeans, Übergangsjacke und Sneaker'), findsOneWidget);
      expect(await worn(tester), isEmpty);
      semantics.dispose();
    });

    testWidgets('„Mehr Outfits“ zeigt je sechs weitere, bei 18 ist Schluss', (tester) async {
      await tester.runAsync(() async {
        for (var i = 1; i <= 6; i++) {
          await add('Shirt $i');
          await db.addCloth(clothFrom(clothIdea('Shorts')!, today: day).copyWith(name: Value('Shorts $i')));
        }
      });
      await open(tester, sky: warm, size: const Size(360, 4600));
      final first = [for (final e in tiles.evaluate()) (e.widget as Semantics).properties.label];
      expect(first, hasLength(6));
      await tap(tester, find.text('Mehr Outfits'));
      expect([for (final e in tiles.evaluate().take(6)) (e.widget as Semantics).properties.label], first);
      expect(tiles, findsNWidgets(12));
      await tap(tester, find.text('Mehr Outfits'));
      expect(tiles, findsNWidgets(18));
      expect(find.text('Mehr Outfits'), findsNothing);
      // ein anderer Anlass fängt wieder mit sechs an
      await tap(tester, find.text('Zuhause'));
      expect(tiles, findsNWidgets(6));
    });

    testWidgets('genau ein Outfit: volle Breite und ein Satz', (tester) async {
      await have(tester, ['T-Shirt', 'Shorts', 'Sandalen']);
      await open(tester, sky: warm);
      expect(tester.getSize(tiles).width, 328);
      expect(find.text('Mehr passt gerade nicht zu diesem Wetter und Anlass.'), findsOneWidget);
      await have(tester, ['Top']);
      await settle(tester);
      expect(find.text('Mehr passt gerade nicht zu diesem Wetter und Anlass.'), findsNothing);
      expect(tiles, findsNWidgets(2));
    });

    testWidgets('ein Teil fehlt: ein Satz, zur Wäsche nur, wenn dort eins liegt', (tester) async {
      late String shorts;
      await tester.runAsync(() async {
        await add('T-Shirt');
        await add('Sandalen');
      });
      await open(tester, sky: warm);
      expect(find.text('Nichts Sauberes eingetragen: Hose oder Rock.'), findsOneWidget);
      expect(find.text('Zur Wäsche'), findsNothing);
      expect(find.bySemanticsLabel(RegExp(r'Es fehlt: Hose oder Rock\.$')), findsOneWidget);
      await tester.runAsync(() async {
        shorts = await add('Shorts', tone: Tone.dark);
        await db.markClothes([shorts], day, ClothAct.basket);
      });
      await settle(tester);
      await tap(tester, find.text('Zur Wäsche'));
      expect(find.text('Noch im Korb'), findsOneWidget);
      await tap(tester, find.text('Gewaschen'));
      await show(tester, 'Heute');
      expect(find.textContaining('Nichts Sauberes'), findsNothing);
    });

    testWidgets('nichts passt, der Schrank ist nicht leer', (tester) async {
      await have(tester, ['Winterjacke']);
      await open(tester, sky: warm);
      expect(find.text('Für dieses Wetter und diesen Anlass ist nichts eingetragen.'), findsOneWidget);
      expect(find.text('Selbst kombinieren'), findsOneWidget);
    });

    testWidgets('Regen: oben nur angesagt, der Schirm steht im Blatt', (tester) async {
      await have(tester, ['Hemd', 'Jeans', 'Hoodie']);
      await open(tester, sky: (max: 12.0, min: 6.0, rain: true));
      expect(find.text('Regen angesagt.'), findsOneWidget);
      await tap(tester, tiles);
      expect(find.text('Regen angesagt. Nimm einen Schirm mit.'), findsOneWidget);
      await tester.tapAt(const Offset(180, 20));
      await settle(tester);
      await have(tester, ['Regenjacke']);
      await settle(tester);
      await tap(tester, tiles);
      expect(find.textContaining('Schirm'), findsNothing);
    });

    testWidgets('Oberteil und Hose an: groß, „Etwas ändern“, „Doch etwas anderes“ bringt das Raster', (tester) async {
      await tester.runAsync(() async {
        await db.wear([await add('T-Shirt'), await add('Shorts')], day);
        await add('Top');
      });
      await open(tester, sky: warm);
      expect(find.text('Das hast du heute an.'), findsOneWidget);
      expect(find.text('T-Shirt und Shorts'), findsOneWidget);
      expect([tiles, find.text('Alltag')], everyElement(findsNothing));
      await takePicture(tester, 'schrank_an');
      await tap(tester, find.text('Doch etwas anderes'));
      // nicht noch einmal das, was er anhat
      expect(find.text('Top, Shorts'), findsOneWidget);
      expect(find.text('T-Shirt, Shorts'), findsNothing);
      await tap(tester, find.text('Top, Shorts'));
      await tap(tester, find.text('Habe ich an'));
      expect(await worn(tester), {'Top', 'Shorts'});
      expect(find.text('Top und Shorts'), findsOneWidget);
    });

    testWidgets('„Doch etwas anderes“ ohne Auswahl sagt es', (tester) async {
      await tester.runAsync(() async => db.wear([await add('T-Shirt'), await add('Jeans')], day));
      await open(tester, sky: warm);
      await tap(tester, find.text('Doch etwas anderes'));
      const none = 'Für dieses Wetter und diesen Anlass ist nichts eingetragen.';
      expect(find.text(none), findsOneWidget);
      // jede Einstellung lädt die Seite neu
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(plantsOn: Value(false))));
      await settle(tester);
      expect(find.text(none), findsOneWidget);
    });

    testWidgets('nur die Hose an: „Dazu passt“, sie ist in jedem Outfit, kein Kleid', (tester) async {
      await tester.runAsync(() async {
        await db.wearPiece(await add('Jeans'), day);
        for (final name in ['Kleid', 'Shorts', 'T-Shirt', 'Top']) {
          await add(name);
        }
      });
      await open(tester, sky: warm);
      expect(find.text('Dazu passt'), findsOneWidget);
      expect(tiles, findsNWidgets(2));
      expect(find.bySemanticsLabel(RegExp('^Outfit: .*Jeans')), findsNWidgets(2));
      await tap(tester, tiles.first);
      await tap(tester, find.text('Habe ich an'));
      expect(await worn(tester), hasLength(2));
    });

    testWidgets('solange freigestellt wird, steht ein Satz da', (tester) async {
      const channel = MethodChannel('schritt/cutout');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) => Completer<String>().future);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.runAsync(() async {
        File('${dir.path}/photos/clothes/a.jpg')
          ..createSync(recursive: true)
          ..writeAsBytesSync([1]);
        final shirt = await add('T-Shirt');
        await add('Shorts');
        await db.changeCloth(shirt, const ClothesCompanion(photo: Value('photos/clothes/a.jpg')));
      });
      await open(tester, sky: warm);
      final line = find.text('Deine Fotos werden noch freigestellt.');
      // jeder Schritt durch den Ordner braucht eine eigene Runde
      for (var i = 0; i < 40 && line.evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(line, findsOneWidget);
    });

    testWidgets('nach der Tagesgrenze gibt es wieder Outfits', (tester) async {
      await tester.runAsync(() async {
        // die Zone steht auf Mittag, mit Tagesbeginn 13 Uhr ist noch gestern
        await db.savePrefs(const SettingsCompanion(dayStartMin: Value(13 * 60)));
        await db.wear([await add('Hemd'), await add('Jeans')], await db.today());
      });
      await open(tester, sky: cool);
      expect(find.text('Das hast du heute an.'), findsOneWidget);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(dayStartMin: Value(4 * 60))));
      await settle(tester);
      expect(find.text('Das hast du heute an.'), findsNothing);
      expect(tiles, findsOneWidget);
    });

    testWidgets('Büro: die Frage steht da, bis sie beantwortet ist, danach im Blatt', (tester) async {
      await tester.runAsync(() async {
        for (final name in ['T-Shirt', 'Hoodie', 'Jeans', 'Sneaker']) {
          final id = await add(name);
          await db.changeCloth(id, const ClothesCompanion(occasions: Value(3)));
        }
      });
      await open(tester, sky: (max: 19.0, min: 14.0, rain: false));
      const question = 'Wie ist es bei dir im Büro?';
      expect(find.text(question), findsNothing);
      await tap(tester, find.text('Büro'));
      expect(find.text(question), findsOneWidget);
      await takePicture(tester, 'schrank_buero');
      await tap(tester, find.text('Locker'));
      expect((await read(tester, db.prefs)).office, Office.easy);
      expect(find.text(question), findsNothing);
      await tap(tester, tiles.first);
      expect(find.text('Passt fürs Büro.'), findsOneWidget);
      await tester.tapAt(const Offset(180, 20));
      await settle(tester);
      await tap(tester, find.text('Mild'));
      expect(find.text(question), findsOneWidget);
      await tap(tester, find.text('Ordentlich'));
      expect((await read(tester, db.prefs)).office, Office.neat);
      // auch die Vorgabe selbst gilt als Antwort
      expect(find.text(question), findsNothing);
    });
  });

  group('Blatt eines Outfits', () {
    testWidgets('„Habe ich an“ trägt alles einmal ein, mit Rückgängig', (tester) async {
      await have(tester, ['Hemd', 'Hoodie', 'Jeans', 'Regenjacke', 'Sneaker', 'Shorts']);
      await open(tester, sky: cool);
      await tap(tester, tiles);
      final wear = find.text('Habe ich an');
      await tester.tap(wear);
      await tester.tap(wear, warnIfMissed: false);
      await settle(tester);
      expect(await worn(tester), {'Hemd', 'Hoodie', 'Jeans', 'Regenjacke', 'Sneaker'});
      expect(await read(tester, db.clothEvents), hasLength(5));
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('Das hast du heute an.'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      expect(await worn(tester), isEmpty);
      expect(tiles, findsOneWidget);
    });

    testWidgets('scheitert es, sagt ein Satz das und nichts ist eingetragen', (tester) async {
      await have(tester, ['T-Shirt', 'Shorts']);
      await open(tester, sky: warm);
      await full(tester, 'clothes_log', 'INSERT');
      await tap(tester, tiles);
      await tap(tester, find.text('Habe ich an'));
      expect(find.text(notSaved), findsOneWidget);
      expect(await worn(tester), isEmpty);
    });

    testWidgets('„Passt nicht“ auch für die Regel, mit Rückgängig, andere Schuhe helfen nicht', (tester) async {
      await have(tester, ['T-Shirt', 'Top', 'Shorts', 'Sandalen']);
      await open(tester, sky: warm);
      await tap(tester, find.text('Top, Shorts'));
      await tap(tester, find.text('Passt nicht'));
      expect(find.text(matchGone), findsOneWidget);
      expect(find.text('Top, Shorts'), findsNothing);
      await tap(tester, find.text('Rückgängig'));
      expect(find.text('Top, Shorts'), findsOneWidget);
      await tap(tester, find.text('Top, Shorts'));
      await tap(tester, find.text('Passt nicht'));
      await tester.runAsync(() async {
        final sandals = (await db.liveClothes()).firstWhere((c) => c.name == 'Sandalen');
        await db.markClothes([sandals.id], day, ClothAct.basket);
      });
      await settle(tester);
      expect(find.text('Top, Shorts'), findsNothing);
      expect(find.text('T-Shirt, Shorts'), findsOneWidget);
    });

    testWidgets('fehlt die Hose, gibt es kein „Passt nicht“', (tester) async {
      await have(tester, ['T-Shirt', 'Sandalen']);
      await open(tester, sky: warm);
      await tap(tester, tiles);
      expect(find.text('Habe ich an'), findsOneWidget);
      expect(find.text('Passt nicht'), findsNothing);
    });

    testWidgets('nach „Passt nicht“ selbst gespeichert: es steht wieder da', (tester) async {
      await have(tester, ['T-Shirt', 'Shorts', 'Sandalen']);
      await open(tester, sky: warm);
      await tap(tester, tiles);
      await tap(tester, find.text('Passt nicht'));
      expect(tiles, findsNothing);
      await tap(tester, find.text('Selbst kombinieren'));
      await tap(tester, find.text('Speichern'));
      expect(find.text('Outfit gespeichert.'), findsOneWidget);
      await tester.pageBack();
      await settle(tester);
      expect(find.text('Selbst gespeichert'), findsOneWidget);
      await tap(tester, find.text('Outfits ansehen'));
      expect(find.text('Selbst gespeichert'), findsOneWidget);
      await tap(tester, tiles);
      expect(find.text('Passt nicht'), findsOneWidget);
    });

    testWidgets('„Tauschen“ nimmt die Teile mit', (tester) async {
      await have(tester, ['T-Shirt', 'Top', 'Shorts']);
      await open(tester, sky: warm);
      await tap(tester, find.text('Top, Shorts'));
      await tap(tester, find.text('Tauschen'));
      expect(find.byType(CombineScreen), findsOneWidget);
      expect(find.text('Top'), findsOneWidget);
      await tap(tester, find.text('Habe ich an'));
      expect(find.byType(CombineScreen), findsNothing);
      expect(find.text('Eingetragen.'), findsOneWidget);
      expect(await worn(tester), {'Top', 'Shorts'});
      await tap(tester, find.text('Rückgängig'));
      expect(await worn(tester), isEmpty);
    });
  });

  testWidgets('eigene Sache: scheitert das Speichern, bleibt der Name stehen', (tester) async {
    await open(tester);
    await tap(tester, find.text('Sache'));
    await tester.enterText(find.byType(TextField), 'Weste');
    await tester.pump();
    await full(tester, 'clothes', 'INSERT');
    await tap(tester, find.text('Anlegen'));
    expect(find.text(notSaved), findsOneWidget);
    expect(find.text('Weste'), findsOneWidget);
    await space(tester);
    await tap(tester, find.text('Anlegen'));
    expect((await read(tester, db.liveClothes)).single.name, 'Weste');
  });

  group('Wäsche', () {
    testWidgets('Ladung mit Rückgängig für alle, die Jacke ohne Etikett bleibt einzeln', (tester) async {
      await tester.runAsync(() async {
        final ids = [
          for (var i = 1; i <= 5; i++) await add('Shirt $i', tone: Tone.dark, care: i == 1 ? Care.c30 : Care.c40),
          await add('Winterjacke', tone: Tone.dark),
          await add('Bluse', tone: Tone.light, care: Care.hand),
        ];
        await db.markClothes(ids, day, ClothAct.basket);
      });
      await open(tester, sky: cool);
      expect(find.text('Eine Ladung Wäsche ist voll.'), findsOneWidget);
      await tap(tester, find.text('Zur Wäsche'));
      expect(find.text('Dunkel, 30 Grad: 5 Sachen'), findsOneWidget);
      expect(find.text('Lieber einzeln'), findsOneWidget);
      expect(find.text('Nur Handwäsche'), findsOneWidget);
      await takePicture(tester, 'schrank_waesche');
      await tap(tester, find.text('Gewaschen').first);
      expect(find.text('Gewaschen: 5 Sachen'), findsOneWidget);
      expect(find.text('Dunkel, 30 Grad: 5 Sachen'), findsNothing);
      await tap(tester, find.text('Rückgängig'));
      expect(find.text('Dunkel, 30 Grad: 5 Sachen'), findsOneWidget);
    });

    testWidgets('Farbe gleich in der Karte antippen, mit Rückgängig; der zweite schnelle Tipp zählt nicht', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await db.markClothes([await add('Hemd'), await add('Jeans')], day, ClothAct.basket);
      });
      await open(tester, scale: 2);
      await show(tester, 'Wäsche');
      expect(find.text('Farbe fehlt noch'), findsOneWidget);
      await tester.ensureVisible(find.text('Dunkel').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Dunkel').first);
      await tester.tap(find.text('Dunkel').last, warnIfMissed: false);
      await settle(tester);
      Future<int> dark() async => (await read(tester, db.liveClothes)).where((c) => c.tone == Tone.dark).length;
      expect(await dark(), 1);
      expect(find.text('Dunkel, 30 Grad'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      expect(await dark(), 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Farbe antippen scheitert: es steht da und bleibt offen', (tester) async {
      await tester.runAsync(() async => db.markClothes([await add('Jeans')], day, ClothAct.basket));
      await open(tester);
      await show(tester, 'Wäsche');
      await full(tester, 'clothes', 'UPDATE');
      await tap(tester, find.text('Dunkel'));
      expect(find.text(notSaved), findsOneWidget);
      expect(find.text('Farbe fehlt noch'), findsOneWidget);
    });
  });

  group('Blatt eines Teils', () {
    testWidgets('„Habe ich an“ ersetzt nur seinen Platz, „Doch nicht an“ nimmt es zurück', (tester) async {
      await tester.runAsync(() async {
        await db.wear([await add('T-Shirt'), await add('Shorts')], day);
        await add('Top');
      });
      await open(tester, sky: warm);
      if (!await openCloth(tester, 'Top')) return;
      await tap(tester, find.text('Habe ich an'));
      expect(find.text('Heute an: Top'), findsOneWidget);
      expect(await worn(tester), {'Top', 'Shorts'});
      await tap(tester, find.text('Top'));
      await tap(tester, find.text('Doch nicht an'));
      expect(await worn(tester), {'Shorts'});
      await tap(tester, find.text('Rückgängig'));
      expect(await worn(tester), {'Top', 'Shorts'});
    });

    testWidgets('nach „Doch etwas anderes“ ein Teil angezogen: „Heute“ zeigt wieder, was er anhat', (tester) async {
      await tester.runAsync(() async {
        await db.wear([await add('T-Shirt'), await add('Shorts')], day);
        await add('Top');
      });
      await open(tester, sky: warm);
      await tap(tester, find.text('Doch etwas anderes'));
      expect(find.text('Das hast du heute an.'), findsNothing);
      await openCloth(tester, 'Top');
      await tap(tester, find.text('Habe ich an'));
      await tap(tester, find.text('Heute'));
      expect(find.text('Das hast du heute an.'), findsOneWidget);
      expect(find.text('Top und Shorts'), findsOneWidget);
    });

    testWidgets('in die Wäsche und zurück; scheitert es, bleibt sie sauber', (tester) async {
      await have(tester, ['Jeans']);
      await open(tester, sky: cool);
      await full(tester, 'clothes_log', 'INSERT');
      if (!await openCloth(tester, 'Jeans')) return;
      await tap(tester, find.text('In die Wäsche'));
      expect(find.text(notSaved), findsOneWidget);
      await space(tester);
      await tap(tester, find.text('Jeans'));
      await tap(tester, find.text('In die Wäsche'));
      expect(find.text('Im Wäschekorb: Jeans'), findsOneWidget);
      await tap(tester, find.text('Jeans'));
      await tap(tester, find.text('Gewaschen'));
      expect(find.text('Gewaschen: Jeans'), findsOneWidget);
    });

    testWidgets('„Kombinieren“ bringt das Teil mit, die getragene Hose bleibt', (tester) async {
      await tester.runAsync(() async {
        await db.wearPiece(await add('Jeans'), day);
        for (final name in ['Shorts', 'T-Shirt', 'Top']) {
          await add(name);
        }
      });
      await open(tester, sky: warm);
      if (!await openCloth(tester, 'Top')) return;
      await tap(tester, find.text('Kombinieren'));
      await tap(tester, find.text('Habe ich an'));
      expect(await worn(tester), {'Top', 'Jeans'});
    });

    testWidgets('„Ändern“ öffnet das Formular, Weggeben mit Rückgängig', (tester) async {
      await have(tester, ['Jeans']);
      await open(tester);
      if (!await openCloth(tester, 'Jeans')) return;
      await tap(tester, find.text('Ändern'));
      await tap(tester, find.text('Weggeben'));
      expect(await read(tester, db.liveClothes), isEmpty);
      await tap(tester, find.text('Rückgängig'));
      expect(await read(tester, db.liveClothes), hasLength(1));
    });
  });

  // das Formular allein, der Weg dahin führt über „Sachen“
  Future<void> openEditor(WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final cuts = CutOuts(db);
    addTearDown(cuts.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: OutlinedButton(
                onPressed: () async {
                  final cloth = (await db.liveClothes()).single;
                  if (!context.mounted) return;
                  await Navigator.push<Change>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => ClothEditor(
                        db: db,
                        kit: PhotoKit(waker: FakeWaker(), lens: FakeLens.new, shrink: (jpeg, _) async => jpeg),
                        cloth: cloth,
                        cuts: cuts,
                      ),
                    ),
                  );
                },
                child: const Text('Formular'),
              ),
            ),
          ),
        ),
      ),
    );
    await tap(tester, find.text('Formular'));
  }

  testWidgets('Editor: Farbe setzt den Ton, Weggeben', (tester) async {
    await tester.runAsync(() => add('Jeans'));
    await openEditor(tester);
    await takePicture(tester, 'schrank_editor');
    await tap(tester, find.text('Mehr angeben'));
    // ein Hinweis im Knoten des Felds ginge auf Android verloren
    expect(tester.getSemantics(find.text('In der Wäsche zählt sie als')).flagsCollection.isTextField, isFalse);
    expect(tester.getSemantics(find.widgetWithText(TextField, 'Eigene Farbe')).label, 'Farbe\nEigene Farbe');
    await tap(tester, find.text('Weiß'));
    await tap(tester, find.text('Speichern'));
    final jeans = (await read(tester, db.liveClothes)).single;
    expect((jeans.color, jeans.tone), ('Weiß', Tone.light));
    await tap(tester, find.text('Formular'));
    await tap(tester, find.text('Weggeben'));
    expect(await read(tester, db.liveClothes), isEmpty);
  });

  testWidgets('Editor: ohne Namen fehlt etwas, beim Verlassen mit Änderung kommt die Frage', (tester) async {
    await tester.runAsync(() => add('Jeans'));
    await openEditor(tester);
    await tester.enterText(find.byType(TextField).first, '');
    await tap(tester, find.text('Speichern'));
    expect(find.text('Gib der Sache noch einen Namen.'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog).evaluate().isNotEmpty || find.byType(BottomSheet).evaluate().isNotEmpty, isTrue);
  });

  testWidgets('Foto im Editor: ohne Speichern ist die Datei wieder weg, mit Speichern die alte', (tester) async {
    final photos = Directory('${dir.path}/photos/clothes');
    int count() => photos.existsSync() ? photos.listSync().length : 0;

    Future<void> shoot() async {
      await tester.tap(find.byIcon(Icons.photo_camera_rounded).first);
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.byType(Shutter));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await settle(tester);
    }

    await tester.runAsync(() => add('Jeans'));
    await openEditor(tester);
    await shoot();
    expect(count(), 1);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tap(tester, find.text('Verwerfen'));
    // die Seite ist erst nach ihrer Bewegung weg, dann erst wird gelöscht
    await settle(tester);
    expect(count(), 0);

    for (var i = 0; i < 2; i++) {
      await tap(tester, find.text('Formular'));
      await shoot();
      await tap(tester, find.text('Speichern'));
      expect(count(), 1, reason: '$i');
    }
    final jeans = (await read(tester, db.liveClothes)).single;
    expect(File('${dir.path}/${jeans.photo}').existsSync(), isTrue);
  });

  testWidgets('die Kachel ist der Knopf, nicht das Bild darin', (tester) async {
    await have(tester, ['T-Shirt', 'Shorts']);
    await open(tester, sky: warm);
    final figure = find.byType(OutfitFigure);
    expect(figure, findsOneWidget);
    expect(find.descendant(of: figure, matching: find.byType(InkWell)), findsNothing);
    expect(
      find.ancestor(of: figure, matching: find.byWidgetPredicate((w) => w is InkWell && w.onTap != null)),
      findsOneWidget,
    );
    // im Blatt und in „Das hast du heute an.“ ist die Figur nur ein Bild
    await tap(tester, tiles);
    final sheet = find.descendant(of: find.byType(BottomSheet), matching: figure);
    expect(
      find.ancestor(of: sheet, matching: find.byWidgetPredicate((w) => w is InkWell && w.onTap != null)),
      findsNothing,
    );
  });

  testWidgets('hell, dunkel, 200 %, lange Namen: nichts läuft über, Kontrast und Tippflächen stimmen', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.runAsync(() async {
      final ids = <String, String>{};
      for (final (name, tone, care) in [
        ('T-Shirt', Tone.light, Care.c40),
        ('Hoodie', Tone.dark, Care.c30),
        ('Jeans', Tone.dark, Care.c40),
        ('Stoffhose', Tone.dark, Care.c40),
        ('Regenjacke', null, null),
        ('Sneaker', null, null),
        ('Kleid', Tone.color, Care.gentle),
        ('Mütze', null, null),
        ('Donaudampfschifffahrtsgesellschaftsshirt', Tone.dark, Care.hand),
      ]) {
        ids[name] = await add(name, tone: tone, care: care);
      }
      await db.wear([ids['Kleid']!], daysBefore(day, 5));
      await db.markClothes([ids['Mütze']!, ids['Kleid']!], day, ClothAct.basket);
      await db.keepMatches([], [
        (
          ids: [ids['T-Shirt']!, ids['Hoodie']!, ids['Jeans']!],
          why: 'Das helle Shirt hebt die dunkle Jeans, der Hoodie hält beides ruhig zusammen.',
          style: 9,
        ),
      ]);
      await db.keepOutfit([ids['T-Shirt']!, ids['Hoodie']!, ids['Stoffhose']!]);
    });
    for (final (name, scale, look, size) in [
      ('hell', 1.0, Brightness.light, const Size(360, 1700)),
      ('dunkel', 1.0, Brightness.dark, const Size(360, 1700)),
      ('200', 2.0, Brightness.light, const Size(360, 2600)),
    ]) {
      Future<void> check(String view, {bool picture = true}) async {
        expect(tester.takeException(), isNull, reason: '$view $name');
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(bigText));
        await takePicture(tester, 'schrank_${view}_$name');
      }

      await open(tester, sky: (max: 12.0, min: 6.0, rain: true), scale: scale, look: look, size: size);
      await check('heute');
      tester.view.physicalSize = const Size(360, 780);
      await settle(tester);
      await tap(tester, find.text('Passt: 9\u00a0von\u00a010').first);
      await check('blatt');
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.byType(BottomSheet), findsNothing);
      tester.view.physicalSize = size;
      await settle(tester);
      await tap(tester, find.text('Outfits ansehen'));
      await check('gespeichert');
      await tester.pageBack();
      await settle(tester);
      await show(tester, 'Wäsche');
      await check('waesche');
    }
    semantics.dispose();
  });
}
