import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/wardrobe.dart';
import 'package:schritt/features/shell/camera_screen.dart';
import 'package:schritt/features/shell/own_photo.dart';
import 'package:schritt/features/wake/lens.dart';
import 'package:schritt/features/wardrobe/wardrobe.dart';
import 'package:schritt/features/wardrobe/wardrobe_screen.dart';
import 'package:schritt/src/rust/api/wardrobe.dart';
import 'package:schritt/features/today/today.dart' show daysBefore;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/weather/weather.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';

// mit echter Schrift misst sie bei 13 dp nur die Kantenglättung, inkSoft prüft theme_test; der Kopf ist ein Foto
final bigText = CustomMinimumContrastGuideline(
  finder: find.byWidgetPredicate((w) => w is Text && (w.style?.fontSize ?? 16) > 13 && w.style?.color != Colors.white),
);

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
  final wear = find.text('Habe ich alles an');
  bool seen(Finder f) => f.evaluate().isNotEmpty;

  testWidgets('leer: ein Satz, ein Tipp legt eine Sache an', (tester) async {
    await open(tester);
    expect(find.text(wardrobeEmpty), findsOneWidget);
    expect(find.text('Heute anziehen'), findsNothing);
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

  testWidgets('das Wetter wählt vor, ein Doppeltipp auf „Habe ich alles an“ trägt einmal ein, Rückgängig', (
    tester,
  ) async {
    await tester.runAsync(() async {
      for (final name in ['Hemd', 'Hoodie', 'Jeans', 'Regenjacke', 'Sneaker', 'Shorts']) {
        await add(name);
      }
    });
    await open(tester, sky: cool);
    expect(find.text('12\u00a0°C, kühl'), findsOneWidget);
    expect(find.text('Regen angesagt.'), findsNothing);
    await tester.ensureVisible(wear);
    await tester.tap(wear);
    await tester.tap(wear, warnIfMissed: false);
    await settle(tester);
    final names = {for (final c in await read(tester, db.liveClothes)) c.id: c.name};
    final worn = await read(tester, db.clothEvents);
    expect([for (final e in worn) names[e.clothId]]..sort(), ['Hemd', 'Hoodie', 'Jeans', 'Regenjacke', 'Sneaker']);
    expect(find.text('Das hast du heute an.'), findsOneWidget);
    await tap(tester, find.text('Rückgängig'));
    expect(await read(tester, db.clothEvents), isEmpty);
    expect(wear, findsOneWidget);
  });

  testWidgets('„Doch etwas anderes“ ersetzt das Outfit des Tages', (tester) async {
    await tester.runAsync(() async {
      for (final name in ['T-Shirt', 'Top', 'Jeans']) {
        await add(name);
      }
    });
    await open(tester, sky: (max: 25.0, min: 15.0, rain: false));
    Future<Set<String>> worn() async => {for (final e in await read(tester, db.clothEvents)) e.clothId};
    await tap(tester, wear);
    final first = await worn();
    await tap(tester, find.text('Doch etwas anderes'));
    await tap(tester, wear);
    expect(find.text('Das hast du heute an.'), findsOneWidget);
    final second = await worn();
    expect((first.length, second.length), (2, 2));
    expect(second, isNot(first));

    // auch nach einem anderen Chip nicht das, was er gerade anhat
    await tap(tester, find.text('Doch etwas anderes'));
    await tap(tester, find.text('Mild'));
    await tap(tester, wear);
    expect(await worn(), isNot(second));
  });

  testWidgets('„Doch etwas anderes“ ohne Auswahl sagt es', (tester) async {
    await tester.runAsync(() async => db.wear([await add('T-Shirt'), await add('Jeans')], day));
    await open(tester, sky: (max: 25.0, min: 15.0, rain: false));
    await tap(tester, find.text('Doch etwas anderes'));
    expect(find.text('Mehr passt gerade nicht zu diesem Wetter und Anlass.'), findsOneWidget);
    // jede Einstellung lädt die Seite neu
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(plantsOn: Value(false))));
    await settle(tester);
    expect(find.text('Mehr passt gerade nicht zu diesem Wetter und Anlass.'), findsOneWidget);
  });

  testWidgets('nach der Tagesgrenze gibt es einen neuen Vorschlag', (tester) async {
    await tester.runAsync(() async {
      // die Zone steht auf Mittag, mit Tagesbeginn 13 Uhr ist noch gestern
      await db.savePrefs(const SettingsCompanion(dayStartMin: Value(13 * 60)));
      await db.wear([await add('Jeans')], await db.today());
    });
    await open(tester, sky: cool);
    expect(find.text('Das hast du heute an.'), findsOneWidget);
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(dayStartMin: Value(4 * 60))));
    await settle(tester);
    expect(find.text('Das hast du heute an.'), findsNothing);
    expect(wear, findsOneWidget);
    expect(find.text('zuletzt gestern'), findsOneWidget);
  });

  testWidgets('ohne Wetter ist nichts vorgewählt, ein Chip bringt den Vorschlag', (tester) async {
    await tester.runAsync(() => add('T-Shirt'));
    await open(tester);
    expect(find.text('1 Sache'), findsOneWidget);
    expect(wear, findsNothing);
    await tap(tester, find.text('Warm'));
    expect(wear, findsOneWidget);
    expect(find.text('Nichts Sauberes eingetragen: Hose oder Rock, Schuhe.'), findsOneWidget);
  });

  testWidgets('„Anderes Outfit“ wechselt sichtbar, gibt es keins, sagt ein Satz das', (tester) async {
    await tester.runAsync(() async {
      for (final name in ['T-Shirt', 'Top', 'Shorts', 'Sandalen']) {
        await add(name);
      }
    });
    await open(tester, sky: (max: 28.0, min: 18.0, rain: false));
    String shown() => [
      for (final name in ['T-Shirt', 'Top'])
        if (find.text(name).evaluate().length == 2) name,
    ].join();
    final first = shown();
    await tap(tester, find.text('Anderes Outfit'));
    expect({first, shown()}, {'T-Shirt', 'Top'});
    await tester.runAsync(() async {
      final top = (await db.liveClothes()).firstWhere((c) => c.name == 'Top');
      await db.dropCloth(top.id);
    });
    await settle(tester);
    await tap(tester, find.text('Anderes Outfit'));
    expect(find.text('Mehr passt gerade nicht zu diesem Wetter und Anlass.'), findsOneWidget);
    expect(find.text('Anderes Outfit'), findsNothing);

    await tester.runAsync(() => add('Bluse'));
    await settle(tester);
    expect(find.text('Mehr passt gerade nicht zu diesem Wetter und Anlass.'), findsNothing);
    expect(find.text('Anderes Outfit'), findsOneWidget);
  });

  group('je Teil', () {
    const warm = (max: 25.0, min: 15.0, rain: false);

    // der Eintrag im Vorschlag, nicht der unter „Meine Sachen“
    Finder part(String name) => find.bySemanticsLabel('$name, habe ich an');
    Finder swap(String name) => find.bySemanticsLabel('$name tauschen');
    Future<Set<String>> worn(WidgetTester tester) async {
      final names = {for (final c in await read(tester, db.liveClothes)) c.id: c.name};
      return {for (final e in await read(tester, db.clothEvents)) names[e.clothId]!};
    }

    // so lange ist die Seite nach einem Tipp gegen den zweiten gesperrt
    Future<void> pause(WidgetTester tester) =>
        tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1050)));

    Future<void> have(WidgetTester tester, List<String> names) => tester.runAsync(() async {
      for (final name in names) {
        await add(name);
      }
    });

    testWidgets('„Habe ich an“ trägt nur das eine ein, der Rest bleibt stehen, Rückgängig', (tester) async {
      final semantics = tester.ensureSemantics();
      await have(tester, ['T-Shirt', 'Shorts', 'Sandalen']);
      await open(tester, sky: warm);
      await tester.tap(part('T-Shirt'));
      await tester.tap(part('T-Shirt'), warnIfMissed: false);
      await settle(tester);
      expect(await worn(tester), {'T-Shirt'});
      expect(find.text('Heute an: T-Shirt'), findsOneWidget);
      expect((part('Shorts').evaluate().length, part('Sandalen').evaluate().length), (1, 1));
      expect((swap('T-Shirt').evaluate().length, swap('Shorts').evaluate().length), (0, 1));
      // der Haken steht hell auf der dunklen Pille
      final check = find.descendant(of: find.byType(ChoiceChip), matching: find.byIcon(Icons.check_rounded));
      expect(tester.widget<Icon>(check).color, Palette.of(tester.element(check)).onPill);
      await tap(tester, find.text('Rückgängig'));
      expect(await worn(tester), isEmpty);
      await pause(tester);

      for (final name in ['T-Shirt', 'Shorts', 'Sandalen']) {
        await tap(tester, part(name));
        await pause(tester);
      }
      expect(await worn(tester), {'T-Shirt', 'Shorts', 'Sandalen'});
      expect(find.text('Das hast du heute an.'), findsOneWidget);
      // doch nicht: das eine ist wieder offen
      await tap(tester, part('Sandalen'));
      expect(await worn(tester), {'T-Shirt', 'Shorts'});
      expect(find.text('Doch nicht an: Sandalen'), findsOneWidget);
      expect(swap('Sandalen'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('neu geöffnet: was er anhat, und „Noch etwas dazu“ zeigt den Rest', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(() async {
        await db.wearPiece(await add('T-Shirt'), day);
        await add('Shorts');
      });
      await open(tester, sky: warm);
      expect(find.text('Das hast du heute an.'), findsOneWidget);
      expect(part('Shorts'), findsNothing);
      await tap(tester, find.text('Noch etwas dazu'));
      await tap(tester, wear);
      expect(await worn(tester), {'T-Shirt', 'Shorts'});
      expect(find.text('Noch etwas dazu'), findsNothing);
      semantics.dispose();
    });

    testWidgets('Tauschen wechselt nur dieses Teil und geht reihum', (tester) async {
      final semantics = tester.ensureSemantics();
      await have(tester, ['T-Shirt', 'Top', 'Bluse', 'Shorts', 'Rock', 'Sandalen', 'Rollkragen']);
      await open(tester, sky: warm);
      final tops = <String>[];
      for (var i = 0; i < 4; i++) {
        tops.add(['T-Shirt', 'Top', 'Bluse'].singleWhere((n) => seen(part(n))));
        expect(['Shorts', 'Rock'].where((n) => seen(part(n))), hasLength(1));
        await tap(tester, swap(tops.last));
      }
      final bottom = ['Shorts', 'Rock'].singleWhere((n) => seen(part(n)));
      // reihum durch alle, der Rollkragen ist zu warm
      expect((tops.toSet().length, tops.last), (3, tops.first));
      final top = ['T-Shirt', 'Top', 'Bluse'].singleWhere((n) => seen(part(n)));
      expect(top, tops[1]);
      await tap(tester, wear);
      expect(await worn(tester), {top, bottom, 'Sandalen'});
      semantics.dispose();
    });

    testWidgets('passt nichts anderes, sagt ein Satz das, und nur dort', (tester) async {
      final semantics = tester.ensureSemantics();
      await have(tester, ['T-Shirt', 'Shorts', 'Jeans', 'Sandalen']);
      await open(tester, sky: warm);
      await tap(tester, swap('T-Shirt'));
      expect(find.text('Dafür passt gerade nichts anderes.'), findsOneWidget);
      expect((swap('T-Shirt').evaluate().length, swap('Shorts').evaluate().length), (0, 1));
      expect(part('T-Shirt'), findsOneWidget);
      // eine Jeans ist für warm nicht dünn genug
      await tap(tester, swap('Shorts'));
      expect(find.text('Dafür passt gerade nichts anderes.'), findsNWidgets(2));
      await tester.runAsync(() => add('Top'));
      await settle(tester);
      expect(find.text('Dafür passt gerade nichts anderes.'), findsNothing);
      await tap(tester, swap('T-Shirt'));
      expect(part('Top'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('das Getauschte kommt in die Wäsche: der Vorschlag steht wieder da', (tester) async {
      final semantics = tester.ensureSemantics();
      await have(tester, ['T-Shirt', 'Top', 'Shorts']);
      await open(tester, sky: warm);
      final first = seen(part('T-Shirt')) ? 'T-Shirt' : 'Top';
      final second = first == 'Top' ? 'T-Shirt' : 'Top';
      await tap(tester, swap(first));
      expect(part(second), findsOneWidget);
      await tap(tester, find.bySemanticsLabel('$second in die Wäsche'));
      expect((part(first).evaluate().length, part(second).evaluate().length), (1, 0));
      semantics.dispose();
    });

    testWidgets('„Doch etwas anderes“ und dann nur ein Teil: es ersetzt seins, der Rest bleibt an', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(() async {
        await db.wear([await add('T-Shirt'), await add('Shorts')], day);
        await add('Top');
      });
      await open(tester, sky: warm);
      await tap(tester, find.text('Doch etwas anderes'));
      await tap(tester, part('Top'));
      expect(await worn(tester), {'Top', 'Shorts'});
      expect(find.text('Das hast du heute an.'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('zur Hose, die er anhat, kommt ein Oberteil und kein Kleid', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(() async {
        await add('Kleid');
        await db.wearPiece(await add('Shorts'), day);
        // zuletzt getragen, das Kleid wäre also zuerst dran
        await db.wear([await add('T-Shirt')], daysBefore(day, 9));
        await db.markClothes([(await db.liveClothes()).last.id], daysBefore(day, 8), ClothAct.washed);
      });
      await open(tester, sky: warm);
      await tap(tester, find.text('Noch etwas dazu'));
      expect((part('T-Shirt').evaluate().length, part('Kleid').evaluate().length), (1, 0));
      expect(part('Shorts'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('getauschtes Zubehör angezogen: das andere bleibt stehen', (tester) async {
      final semantics = tester.ensureSemantics();
      final extras = ['Mütze', 'Schal', 'Handschuhe'];
      await have(tester, extras);
      await open(tester, sky: (max: -2.0, min: -6.0, rain: false));
      final [first, second] = extras.where((n) => seen(part(n))).toList();
      final third = extras.singleWhere((n) => n != first && n != second);
      await tap(tester, swap(second));
      expect((part(first).evaluate().length, part(third).evaluate().length), (1, 1));
      await tap(tester, part(third));
      expect(await worn(tester), {third});
      expect([for (final n in extras) part(n).evaluate().length], [for (final n in extras) n == second ? 0 : 1]);
      semantics.dispose();
    });

    testWidgets('ein Teil angezogen: der übrige Vorschlag bleibt genau so, auch mit Kleid im Schrank', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(() async {
        await add('Kleid');
        await add('Shorts');
        // so ist die Reihenfolge fest: Kleid, T-Shirt, Top
        for (final (name, ago) in [('T-Shirt', 9), ('Top', 5)]) {
          final id = await add(name);
          await db.wear([id], daysBefore(day, ago));
          await db.markClothes([id], daysBefore(day, 1), ClothAct.washed);
        }
      });
      await open(tester, sky: warm);
      await tap(tester, find.text('Anderes Outfit'));
      expect((part('T-Shirt').evaluate().length, part('Shorts').evaluate().length), (1, 1));
      await tap(tester, part('Shorts'));
      expect((part('T-Shirt').evaluate().length, part('Top').evaluate().length), (1, 0));
      await tap(tester, find.text('Rückgängig'));
      expect((part('T-Shirt').evaluate().length, part('Shorts').evaluate().length), (1, 1));
      // kommt es in die Wäsche, rückt etwas anderes nach
      await tap(tester, find.bySemanticsLabel('T-Shirt in die Wäsche'));
      expect((part('T-Shirt').evaluate().length, part('Top').evaluate().length), (0, 1));
      expect(part('Shorts'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('mit eigener Jacke zählt für den Schirm, was er anhat', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(() async {
        await add('Regenjacke');
        await add('T-Shirt');
        await db.wearPiece(await add('Übergangsjacke'), day);
      });
      await open(tester, sky: (max: 12.0, min: 6.0, rain: true));
      await tap(tester, find.text('Noch etwas dazu'));
      expect(find.text('Regen angesagt. Nimm einen Schirm mit.'), findsOneWidget);
      expect(part('Regenjacke'), findsNothing);
      semantics.dispose();
    });

    testWidgets('scheitert es, sagt ein Satz das und nichts ist eingetragen', (tester) async {
      final semantics = tester.ensureSemantics();
      await have(tester, ['T-Shirt', 'Shorts']);
      await open(tester, sky: warm);
      await full(tester, 'clothes_log', 'INSERT');
      await tap(tester, part('T-Shirt'));
      expect(find.text(notSaved), findsOneWidget);
      expect(await read(tester, db.clothEvents), isEmpty);
      await space(tester);
      await pause(tester);
      await tap(tester, part('T-Shirt'));
      expect(await worn(tester), {'T-Shirt'});
      semantics.dispose();
    });

    for (final (name, scale, look) in [
      ('hell', 1.0, Brightness.light),
      ('dunkel', 1.0, Brightness.dark),
      ('200', 2.0, Brightness.light),
    ]) {
      testWidgets('halb angezogen als Bild, Tippflächen und Kontrast, $name', (tester) async {
        final semantics = tester.ensureSemantics();
        await tester.runAsync(() async {
          await db.wearPiece(await add('Hemd'), day);
          for (final name in ['Strickjacke', 'Jeans', 'Übergangsjacke', 'Sneaker']) {
            await add(name);
          }
        });
        await open(tester, sky: cool, scale: scale, look: look, size: Size(360, 3000 * scale));
        await takePicture(tester, 'schrank_an_$name');
        await tap(tester, find.text('Noch etwas dazu'));
        await tap(tester, swap('Jeans'));
        expect(tester.takeException(), isNull);
        await takePicture(tester, 'schrank_halb_$name');
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(bigText));
        semantics.dispose();
      });
    }
  });

  testWidgets('„Meine Sachen“ steht sichtbar über „Oberteile“', (tester) async {
    await tester.runAsync(() => add('T-Shirt'));
    await open(tester);
    TextStyle style(String text) => tester.widget<Text>(find.text(text)).style!;
    expect(style('Meine Sachen').fontWeight!.value, greaterThan(style('Oberteile').fontWeight!.value));
    expect(style('Meine Sachen'), style('Wäsche'));
  });

  testWidgets('Regen: mit Regenjacke nur angesagt, ohne mit Schirm', (tester) async {
    await tester.runAsync(() => add('T-Shirt'));
    await open(tester, sky: (max: 12.0, min: 6.0, rain: true));
    expect(find.text('Regen angesagt. Nimm einen Schirm mit.'), findsOneWidget);
    await tester.runAsync(() => add('Regenjacke'));
    await settle(tester);
    expect(find.text('Regen angesagt.'), findsOneWidget);
  });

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
    await full(tester, 'clothes', 'UPDATE');
    await tap(tester, find.text('Dunkel'));
    expect(find.text(notSaved), findsOneWidget);
    expect(find.text('Farbe fehlt noch'), findsOneWidget);
  });

  testWidgets('In die Wäsche: scheitert es, sagt ein Satz das und es bleibt sauber', (tester) async {
    await tester.runAsync(() => add('Jeans'));
    await open(tester);
    await full(tester, 'clothes_log', 'INSERT');
    await tap(tester, find.text('In die Wäsche'));
    expect(find.text(notSaved), findsOneWidget);
    expect(find.text('Der Wäschekorb ist leer.'), findsOneWidget);
    await space(tester);
    await tap(tester, find.text('In die Wäsche'));
    expect(find.text('im Wäschekorb'), findsOneWidget);
  });

  testWidgets('Büro: ein Satz zum Outfit, die Antwort auf „Wie ist es bei dir im Büro?“ bleibt', (tester) async {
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
    expect(find.textContaining('T-Shirt'), findsOneWidget);
    expect(find.text('Passt fürs Büro.'), findsOneWidget);
    await tap(tester, find.text('Locker'));
    expect((await read(tester, db.prefs)).office, Office.easy);
    expect(find.text('Passt fürs Büro.'), findsOneWidget);
    expect(find.text('T-Shirt'), findsNWidgets(2));
    await takePicture(tester, 'schrank_buero');
    await tap(tester, find.text('Alltag'));
    expect([find.text(question), find.text('Passt fürs Büro.')], everyElement(findsNothing));
  });

  testWidgets('Editor: Farbe setzt den Ton, Weggeben mit Rückgängig', (tester) async {
    await tester.runAsync(() => add('Jeans'));
    await open(tester);
    await tap(tester, find.text('Ändern'));
    await takePicture(tester, 'schrank_editor');
    await tap(tester, find.text('Mehr angeben'));
    // ein Hinweis im Knoten des Felds ginge auf Android verloren
    expect(tester.getSemantics(find.text('In der Wäsche zählt sie als')).flagsCollection.isTextField, isFalse);
    expect(tester.getSemantics(find.widgetWithText(TextField, 'Eigene Farbe')).label, 'Farbe\nEigene Farbe');
    await tap(tester, find.text('Weiß'));
    await tap(tester, find.text('Speichern'));
    final jeans = (await read(tester, db.liveClothes)).single;
    expect((jeans.color, jeans.tone), ('Weiß', Tone.light));
    await tap(tester, find.text('Ändern'));
    await tap(tester, find.text('Weggeben'));
    expect(await read(tester, db.liveClothes), isEmpty);
    await tap(tester, find.text('Rückgängig'));
    expect(await read(tester, db.liveClothes), hasLength(1));
  });

  testWidgets('Editor: ohne Namen fehlt etwas, beim Verlassen mit Änderung kommt die Frage', (tester) async {
    await tester.runAsync(() => add('Jeans'));
    await open(tester);
    await tap(tester, find.text('Ändern'));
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
    await open(tester);
    await tap(tester, find.text('Ändern'));
    await shoot();
    expect(count(), 1);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tap(tester, find.text('Verwerfen'));
    // die Seite ist erst nach ihrer Bewegung weg, dann erst wird gelöscht
    await settle(tester);
    expect(count(), 0);

    for (var i = 0; i < 2; i++) {
      await tap(tester, find.text('Ändern'));
      await shoot();
      await tap(tester, find.text('Speichern'));
      expect(count(), 1, reason: '$i');
    }
    final jeans = (await read(tester, db.liveClothes)).single;
    expect(File('${dir.path}/${jeans.photo}').existsSync(), isTrue);
  });

  testWidgets('ein Foto ist nie ein Knopf, fehlt die Datei, steht das Symbol da', (tester) async {
    await tester.runAsync(() async {
      final id = await add('Jeans');
      await db.changeCloth(id, const ClothesCompanion(photo: Value('photos/clothes/weg.jpg')));
    });
    await open(tester, sky: cool);
    expect(tester.takeException(), isNull);
    final photos = find.byType(OwnPhoto);
    expect(photos, findsWidgets);
    for (final type in [InkWell, GestureDetector]) {
      expect(
        find.ancestor(
          of: photos.last,
          matching: find.byWidgetPredicate(
            (w) =>
                w.runtimeType == type &&
                switch (w) {
                  InkWell(:final onTap) => onTap != null,
                  GestureDetector(:final onTap) => onTap != null,
                  _ => false,
                },
          ),
        ),
        findsNothing,
      );
    }
    expect(find.descendant(of: photos.last, matching: find.byType(InkWell)), findsNothing);
  });

  testWidgets('in der Liste zugeschnitten, im Editor das ganze Foto', (tester) async {
    await tester.runAsync(() async {
      final id = await add('Jeans');
      await db.changeCloth(
        id,
        const ClothesCompanion(photo: Value('photos/clothes/a.jpg'), labelPhoto: Value('photos/clothes/b.jpg')),
      );
    });
    await open(tester);
    Iterable<BoxFit?> fits() => tester
        .widgetList<Image>(find.descendant(of: find.byType(OwnPhoto), matching: find.byType(Image)))
        .map((i) => i.fit);
    expect(fits(), [BoxFit.cover]);
    await tap(tester, find.text('Ändern'));
    await tap(tester, find.text('Mehr angeben'));
    expect(fits(), [BoxFit.contain, BoxFit.contain]);
    expect(tester.getSize(find.byType(OwnPhoto).first).aspectRatio, closeTo(3 / 4, 0.01));
  });

  testWidgets('Hinweis zum Ort nur ohne Ort, „Nein danke“ gilt für immer', (tester) async {
    await tester.runAsync(() => add('Jeans'));
    final weather = Weather(FakeWeather());
    const hint = 'Mit Ort wählt Kriegich das Wetter selbst.';
    await open(tester, weather: weather);
    expect(find.text(hint), findsOneWidget);
    await tap(tester, find.text('Nein danke'));
    expect(find.text(hint), findsNothing);
    await open(tester, weather: weather);
    expect(find.text(hint), findsNothing);
  });

  testWidgets('aus: nur der Schalter, an ist alles wieder da', (tester) async {
    await tester.runAsync(() async {
      await add('Jeans');
      await db.savePrefs(const SettingsCompanion(wardrobeOn: Value(false)));
    });
    await open(tester);
    expect(find.text('Meine Sachen'), findsNothing);
    await tap(tester, find.byType(Switch));
    expect(find.text('Meine Sachen'), findsOneWidget);
  });

  testWidgets('TalkBack nennt die Sache', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.runAsync(() => add('Wollpullover'));
    await open(tester);
    expect(find.bySemanticsLabel('Wollpullover in die Wäsche'), findsOneWidget);
    expect(find.bySemanticsLabel('Wollpullover ändern'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('hell, dunkel, 200 %, lange Namen: nichts läuft über, Kontrast und Tippflächen stimmen', (tester) async {
    await tester.runAsync(() async {
      final ids = <String>[];
      for (final (name, tone, care) in [
        ('T-Shirt', Tone.light, Care.c40),
        ('Hoodie', Tone.dark, Care.c30),
        ('Jeans', Tone.dark, Care.c40),
        ('Regenjacke', null, null),
        ('Sneaker', null, null),
        ('Kleid', Tone.color, Care.gentle),
        ('Mütze', null, null),
        ('Donaudampfschifffahrtsgesellschaftsshirt', Tone.dark, Care.hand),
      ]) {
        ids.add(await add(name, tone: tone, care: care));
      }
      await db.wear([ids[5]], daysBefore(day, 5));
      await db.markClothes([ids[7], ids[6]], day, ClothAct.basket);
    });
    for (final (name, scale, look, size) in [
      ('schrank_hell', 1.0, Brightness.light, const Size(360, 2700)),
      ('schrank_dunkel', 1.0, Brightness.dark, const Size(360, 2700)),
      ('schrank_200', 2.0, Brightness.light, const Size(360, 5600)),
    ]) {
      await open(tester, sky: (max: 12.0, min: 6.0, rain: true), scale: scale, look: look, size: size);
      expect(tester.takeException(), isNull, reason: name);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(bigText));
      await takePicture(tester, name);
      await tap(tester, find.text('Ändern').first);
      await tap(tester, find.text('Mehr angeben'));
      expect(tester.takeException(), isNull, reason: name);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await takePicture(tester, '${name}_editor');
    }
  });
}
