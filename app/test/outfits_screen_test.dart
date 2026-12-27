import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/journeys.dart';
import 'package:schritt/data/wardrobe.dart';
import 'package:schritt/features/journey/journey_screen.dart';
import 'package:schritt/features/journey/packing.dart';
import 'package:schritt/features/shell/tick_list.dart';
import 'package:schritt/features/today/today.dart' show dateLabel, daysBefore;
import 'package:schritt/features/wardrobe/wardrobe.dart';
import 'package:schritt/src/rust/api/wardrobe.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  late String today;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await bareDb();
    await db.savePrefs(
      SettingsCompanion(timeZone: Value(noonZone()), journeyOn: const Value(true), wardrobeOn: const Value(true)),
    );
    today = await db.today();
  });
  tearDown(() => db.close());

  String day(int ahead) => daysBefore(today, -ahead);

  // mit fester Reihenfolge, zwei IDs aus derselben Millisekunde haben keine
  var count = 0;
  Future<void> cloth(String name, {String like = 'T-Shirt'}) => db
      .into(db.clothes)
      .insert(
        clothFrom(
          clothIdea(like)!,
          today: today,
        ).copyWith(id: Value('teil-${count++ + 10}'), name: Value(name), updatedAt: Value(DateTime.now())),
      );

  Future<Journey> trip({int from = 6, int to = 8, Feel? feel = Feel.mild}) async {
    await db.addJourney(
      JourneysCompanion(
        place: const Value('Hamburg'),
        startDay: Value(day(from)),
        endDay: Value(day(to)),
        feel: Value(feel),
      ),
    );
    final j = (await db.liveJourneys()).single;
    await db.acceptTicks(j.id, TickPart.packing, packProposal(j));
    return (await db.journey(j.id))!;
  }

  Future<void> wardrobe({int shirts = 4}) async {
    for (final color in ['Blaues', 'Graues', 'Grünes', 'Weißes'].take(shirts)) {
      await cloth('$color T-Shirt');
    }
    await cloth('Jeans', like: 'Jeans');
    await cloth('Stoffhose', like: 'Stoffhose');
    await cloth('Sneaker', like: 'Sneaker');
  }

  Future<List<TickItem>> packing(WidgetTester tester) async =>
      tickList((await tester.runAsync(() async => (await db.liveJourneys()).single))!.packing);

  Future<void> show(
    WidgetTester tester,
    Journey j, {
    Brightness look = Brightness.light,
    double scale = 1,
    double height = 3200,
  }) async {
    tester.view.physicalSize = Size(360, height);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: buildTheme(look),
        debugShowCheckedModeBanner: false,
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: JourneyScreen(db: db, id: j.id),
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

  final pick = find.text('Outfits aussuchen');
  final take = find.text('Auf die Packliste');
  Finder card(int ahead) => find.byKey(ValueKey(day(ahead)));
  Finder on(int ahead, String text) => find.descendant(of: card(ahead), matching: find.text(text));
  Finder swap(int ahead, String name) => find.descendant(
    of: find.ancestor(of: on(ahead, name), matching: find.byWidgetPredicate((w) => '${w.runtimeType}' == '_PieceRow')),
    matching: find.text('Tauschen'),
  );

  testWidgets('je Tag ein Vorschlag, was im Korb liegt, fehlt', (tester) async {
    final j = (await tester.runAsync(() async {
      await wardrobe();
      final blue = (await db.liveClothes()).firstWhere((c) => c.name == 'Blaues T-Shirt');
      await db.markClothes([blue.id], today, ClothAct.basket);
      return trip();
    }))!;
    await show(tester, j);
    await tap(tester, pick);
    for (final (ahead, shirt) in [(6, 'Graues T-Shirt'), (7, 'Grünes T-Shirt'), (8, 'Weißes T-Shirt')]) {
      expect(on(ahead, dateLabel(day(ahead))), findsOneWidget);
      expect(on(ahead, shirt), findsOneWidget);
      expect(on(ahead, 'Jeans'), findsOneWidget);
      expect(on(ahead, 'Sneaker'), findsOneWidget);
    }
    expect(find.text('Blaues T-Shirt'), findsNothing);
    expect(find.textContaining('reicht'), findsNothing);
  });

  testWidgets('übernehmen: steht auf der Packliste, lässt sich abhaken, noch mal ändert nichts, zurück', (
    tester,
  ) async {
    final j = (await tester.runAsync(() async {
      await wardrobe();
      return trip();
    }))!;
    final before = await packing(tester);
    await show(tester, j);
    expect(find.text('Oberteile, 3'), findsOneWidget);
    await tap(tester, pick);
    await tap(tester, take);
    expect(find.text('Auf der Packliste: 5 Teile'), findsOneWidget);
    expect(find.text('Oberteile, 3'), findsNothing);
    expect(find.textContaining('Oberteile'), findsNothing);
    expect(find.text('Hosen, 1'), findsOneWidget);
    for (final name in ['Blaues T-Shirt', 'Graues T-Shirt', 'Grünes T-Shirt', 'Jeans', 'Sneaker']) {
      expect(find.text(name), findsOneWidget);
    }
    await tap(tester, find.text('Jeans'));
    expect((await packing(tester)).firstWhere((t) => t.name == 'Jeans').done, isTrue);

    await tap(tester, pick);
    await tap(tester, take);
    expect(find.text('Steht schon alles auf der Liste.'), findsOneWidget);
    expect((await packing(tester)).where((t) => t.name.endsWith('T-Shirt')), hasLength(3));

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.runAsync(() => db.dropTick(j.id, TickPart.packing, 'Jeans'));
    await tester.runAsync(() => db.acceptTicks(j.id, TickPart.packing, before));
    await settled(tester, db);
    await tap(tester, pick);
    await tap(tester, take);
    await tap(tester, find.text('Rückgängig'));
    expect(await packing(tester), before);
  });

  testWidgets('tauschen: ein Oberteil nur an dem Tag, die Hose an allen, gibt es nichts, steht es da', (tester) async {
    final j = (await tester.runAsync(() async {
      await wardrobe();
      return trip();
    }))!;
    await show(tester, j);
    await tap(tester, pick);
    await tap(tester, swap(7, 'Graues T-Shirt'));
    expect(on(7, 'Weißes T-Shirt'), findsOneWidget);
    expect(on(6, 'Blaues T-Shirt'), findsOneWidget);
    expect(on(8, 'Grünes T-Shirt'), findsOneWidget);
    await tap(tester, swap(6, 'Jeans'));
    for (final ahead in [6, 7, 8]) {
      expect(on(ahead, 'Stoffhose'), findsOneWidget);
    }
    await tap(tester, swap(8, 'Sneaker'));
    expect(on(8, 'Dafür passt gerade nichts anderes.'), findsOneWidget);
    expect(swap(8, 'Sneaker'), findsNothing);
    await tap(tester, take);
    final names = [for (final t in await packing(tester)) t.name];
    expect(names, containsAll(['Weißes T-Shirt', 'Stoffhose']));
    expect(names, isNot(contains('Graues T-Shirt')));
    expect(names, isNot(contains('Jeans')));
  });

  testWidgets('noch mal aussuchen ersetzt das Alte, Abgehaktes liegt schon im Koffer', (tester) async {
    final j = (await tester.runAsync(() async {
      await wardrobe();
      return trip();
    }))!;
    await show(tester, j);
    await tap(tester, pick);
    await tap(tester, swap(6, 'Blaues T-Shirt'));
    await tap(tester, swap(6, 'Jeans'));
    await tap(tester, take);
    await tap(tester, find.text('Grünes T-Shirt'));
    await tap(tester, find.text('Stoffhose'));
    await tap(tester, pick);
    await tap(tester, on(8, 'Weglassen'));
    await tap(tester, take);
    Future<List<String>> packed() async => [
      for (final t in await packing(tester))
        if (t.group == 'Kleidung' && onList(t)) '${tickText(t)}${t.done ? ' x' : ''}',
    ];
    expect(await packed(), [
      'Unterwäsche, 4',
      'Socken, 4',
      'Warme Schicht, 1',
      'Stoffhose x',
      'Sneaker',
      'Graues T-Shirt',
      'Grünes T-Shirt x',
      'Blaues T-Shirt',
      'Jeans',
    ]);
    await tap(tester, find.text('Rückgängig'));
    expect(await packed(), isNot(contains('Blaues T-Shirt')));
    expect(await packed(), containsAll(['Weißes T-Shirt', 'Stoffhose x']));
  });

  testWidgets('ein übernommenes Oberteil gelöscht: dafür steht wieder eins offen, zurück geht auch', (tester) async {
    final j = (await tester.runAsync(() async {
      await wardrobe();
      return trip();
    }))!;
    await show(tester, j);
    await tap(tester, pick);
    await tap(tester, take);
    Future<int> open() async => (await packing(tester)).firstWhere((t) => t.name == 'Oberteile').count!;
    expect(await open(), 0);
    await tap(tester, find.byTooltip('Graues T-Shirt von der Liste nehmen'));
    expect(find.text('Oberteile, 1'), findsOneWidget);
    await tap(tester, find.text('Rückgängig'));
    expect(find.textContaining('Oberteile'), findsNothing);
    expect(find.text('Graues T-Shirt'), findsOneWidget);
    await tap(tester, find.byTooltip('Graues T-Shirt von der Liste nehmen'));
    await tap(tester, pick);
    await tap(tester, take);
    expect(await open(), 0);
    expect(find.text('Graues T-Shirt'), findsOneWidget);
  });

  testWidgets('einen Tag weglassen und zurückholen, ohne Tage kein Übernehmen', (tester) async {
    final j = (await tester.runAsync(() async {
      await wardrobe();
      return trip(to: 7);
    }))!;
    await show(tester, j);
    await tap(tester, pick);
    await tap(tester, on(6, 'Weglassen'));
    expect(on(6, 'Weggelassen'), findsOneWidget);
    expect(find.text('Blaues T-Shirt'), findsNothing);
    await tap(tester, on(7, 'Weglassen'));
    expect(
      tester.widget<ButtonStyleButton>(find.ancestor(of: take, matching: find.bySubtype<FilledButton>())).enabled,
      isFalse,
    );
    await tap(tester, on(7, 'Doch mitnehmen'));
    await tap(tester, take);
    final names = [for (final t in await packing(tester)) t.name];
    expect(names, contains('Graues T-Shirt'));
    expect(names, isNot(contains('Blaues T-Shirt')));
  });

  testWidgets('reicht der Schrank nicht, steht das da', (tester) async {
    final j = (await tester.runAsync(() async {
      await wardrobe(shirts: 1);
      await cloth('Hemd', like: 'Hemd');
      return trip(to: 9);
    }))!;
    await show(tester, j);
    await tap(tester, pick);
    expect(find.text('Für alle Tage reicht das Saubere gerade nicht.'), findsOneWidget);
    expect(on(8, 'Hemd kommt noch mal dran, mehr Sauberes ist nicht da.'), findsOneWidget);
    expect(on(9, 'Dafür ist nichts Sauberes mehr da: Oberteil.'), findsOneWidget);
    expect(on(9, 'Jeans'), findsOneWidget);
  });

  testWidgets('ohne Wetter erst die Frage, die Antwort steht dann bei der Reise', (tester) async {
    final j = (await tester.runAsync(() async {
      await wardrobe();
      await cloth('Regenjacke', like: 'Regenjacke');
      return trip(feel: null);
    }))!;
    await show(tester, j);
    await tap(tester, pick);
    expect(find.text('Wie wird das Wetter dort?'), findsOneWidget);
    expect(card(6), findsNothing);
    expect(take, findsNothing);
    await tap(tester, find.text('Mild'));
    expect(card(6), findsNothing);
    await takePicture(tester, 'wetter');
    await tap(tester, find.text('Regen'));
    expect(find.text('Wie wird das Wetter dort?'), findsNothing);
    expect(find.textContaining('Wetter: mild, Regen.'), findsOneWidget);
    expect(on(6, 'Blaues T-Shirt'), findsOneWidget);
    expect(on(6, 'Regenjacke'), findsOneWidget);
    final now = (await tester.runAsync(() => db.journey(j.id)))!;
    expect((now.feel, now.rain), (Feel.mild, true));
  });

  testWidgets('das Wetter von der Reise zählt: bei Kälte kommt die Winterjacke dazu', (tester) async {
    final j = (await tester.runAsync(() async {
      await wardrobe();
      await cloth('Winterjacke', like: 'Winterjacke');
      return trip(feel: Feel.cold);
    }))!;
    await show(tester, j);
    await tap(tester, pick);
    expect(find.textContaining('Wetter: kalt.'), findsOneWidget);
    expect(on(6, 'Winterjacke'), findsOneWidget);
    expect(find.text('Im Kleiderschrank noch nicht eingetragen: Pullover oder Strickjacke.'), findsOneWidget);
    expect(find.textContaining('nichts Sauberes mehr da'), findsNothing);
    expect(find.text('Für alle Tage reicht das Saubere gerade nicht.'), findsNothing);
  });

  testWidgets('länger als sieben Tage: nur die ersten sieben', (tester) async {
    final j = (await tester.runAsync(() async {
      await wardrobe();
      return trip(to: 15);
    }))!;
    await show(tester, j, height: 5000);
    await tap(tester, pick);
    expect(card(12), findsWidgets);
    expect(card(13), findsNothing);
    expect(find.text('Das sind die ersten 7 Tage. Danach waschen.'), findsOneWidget);
  });

  testWidgets('Schrank leer, Bereich aus oder schon unterwegs: die Packliste bleibt, wie sie ist', (tester) async {
    final j = (await tester.runAsync(trip))!;
    await show(tester, j);
    expect(pick, findsNothing);
    expect(find.text('Oberteile, 3'), findsOneWidget);

    await tester.runAsync(wardrobe);
    await show(tester, j);
    expect(pick, findsOneWidget);
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(wardrobeOn: Value(false))));
    await settled(tester, db);
    expect(pick, findsNothing);

    await tester.runAsync(() async {
      await db.savePrefs(const SettingsCompanion(wardrobeOn: Value(true)));
      await db.changeJourney(j.id, JourneysCompanion(startDay: Value(day(-1))));
    });
    await settled(tester, db);
    expect(pick, findsNothing);
  });

  testWidgets('speichern geht nicht: die Auswahl bleibt stehen', (tester) async {
    final j = (await tester.runAsync(() async {
      await wardrobe();
      return trip();
    }))!;
    await show(tester, j);
    await tap(tester, pick);
    await tap(tester, on(6, 'Weglassen'));
    await tester.runAsync(
      () => db.customStatement("CREATE TRIGGER voll BEFORE UPDATE ON journeys BEGIN SELECT RAISE(ABORT, 'voll'); END"),
    );
    await tap(tester, take);
    expect(find.text(notSaved), findsOneWidget);
    expect(on(6, 'Weggelassen'), findsOneWidget);
    await tester.runAsync(() => db.customStatement('DROP TRIGGER voll'));
  });

  for (final (look, scale) in [(Brightness.light, 1.0), (Brightness.dark, 1.0), (Brightness.light, 2.0)]) {
    testWidgets('lange Namen, ${look.name}, Schrift $scale: nichts läuft über, Ziele und Namen stimmen', (
      tester,
    ) async {
      final j = (await tester.runAsync(() async {
        await wardrobe(shirts: 1);
        await cloth('Dunkelblaues Langarmshirt mit Donaudampfschifffahrtsknöpfen', like: 'Hemd');
        return trip(to: 9);
      }))!;
      final handle = tester.ensureSemantics();
      await show(tester, j, look: look, scale: scale, height: 5000);
      expect(tester.takeException(), isNull);
      await takePicture(tester, 'reise-${look.name}-$scale');
      await tap(tester, pick);
      await tap(tester, swap(6, 'Sneaker'));
      await tap(tester, on(7, 'Weglassen'));
      expect(tester.takeException(), isNull);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      await takePicture(tester, 'outfits-${look.name}-$scale');
      handle.dispose();
    });
  }
}
