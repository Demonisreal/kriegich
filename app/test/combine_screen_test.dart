import 'dart:io';
import 'dart:math';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/semantics.dart' show SemanticsAction, SemanticsNode;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/health.dart' show Undo;
import 'package:schritt/data/wardrobe.dart';
import 'package:schritt/features/shell/camera_screen.dart';
import 'package:schritt/features/wardrobe/combine_screen.dart';
import 'package:schritt/features/wardrobe/cut_outs.dart';
import 'package:schritt/features/wardrobe/matches.dart';
import 'package:schritt/features/wardrobe/outfit_picture.dart';
import 'package:schritt/features/wardrobe/wardrobe.dart';
import 'package:schritt/src/rust/api/wardrobe.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';
import 'pictures.dart';

final bigText = CustomMinimumContrastGuideline(
  finder: find.byWidgetPredicate((w) => w is Text && (w.style?.fontSize ?? 16) > 13),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  late Directory dir;
  late String day;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    dir = Directory.systemTemp.createTempSync('schritt_reihen_');
    db = await bareDb(dir: dir);
    await db.savePrefs(SettingsCompanion(timeZone: Value(noonZone()), wardrobeOn: const Value(true)));
    day = await db.today();
  });
  tearDown(() async {
    await db.close();
    dir.deleteSync(recursive: true);
  });

  Future<void> have(WidgetTester tester, List<String> names, {List<String> worn = const []}) =>
      tester.runAsync(() async {
        final on = <String>[];
        for (final name in names) {
          final id = await db.addCloth(clothFrom(clothIdea(name) ?? ownCloth(name, ClothPart.top), today: day));
          if (worn.contains(name)) on.add(id);
        }
        await db.wear(on, day);
      });

  Undo? back;

  // brought sind Namen, sky ist warm
  Future<void> open(
    WidgetTester tester, {
    List<String> brought = const [],
    ClothFeel feel = ClothFeel.warm,
    bool rain = false,
    int occasion = everyday,
    bool still = false,
    double scale = 1,
    Brightness look = Brightness.light,
    Size size = const Size(360, 780),
    int seed = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    late List<ClothRow> clothes;
    late List<ClothEvent> log;
    late List<MatchRow> matches;
    await tester.runAsync(() async {
      clothes = await db.liveClothes();
      log = await db.clothEvents();
      matches = await db.liveMatches();
    });
    final worn = {
      for (final e in log)
        if (e.what == ClothAct.worn && e.day == day) e.clothId,
    };
    final cuts = CutOuts(db);
    addTearDown(cuts.dispose);
    back = null;
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: buildTheme(look),
        builder: (context, page) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: still),
          child: RepaintBoundary(key: pictureFrame, child: page),
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async => back = await Navigator.push<Undo>(
                context,
                MaterialPageRoute(
                  builder: (_) => CombineScreen(
                    db: db,
                    kit: PhotoKit(waker: FakeWaker(), lens: FakeLens.new),
                    cuts: cuts,
                    ai: null,
                    clothes: clothes,
                    log: log,
                    matches: matches,
                    worn: headToToe(clothes.where((c) => worn.contains(c.id))),
                    brought: [for (final name in brought) clothes.firstWhere((c) => c.name == name)],
                    ask: ClothAsk(
                      feel: feel,
                      rain: rain,
                      occasion: occasion,
                      today: day,
                      turn: 0,
                      officeFrom: 3,
                      officeTo: 4,
                    ),
                    office: Office.neat,
                    told: Told(),
                    onJudged: (_, _) async {},
                    dice: Random(seed),
                  ),
                ),
              ),
              child: const Text('Auf'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Auf'));
    await settled(tester, db);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await settled(tester, db);
  }

  Future<Set<String>> worn(WidgetTester tester) async => (await tester.runAsync(() async {
    final names = {for (final c in await db.liveClothes()) c.id: c.name};
    return {for (final e in await db.clothEvents()) names[e.clothId]!};
  }))!;

  ShelfRow row(WidgetTester tester, ClothPart part) =>
      tester.widgetList<ShelfRow>(find.byType(ShelfRow)).firstWhere((r) => r.part == part);
  String chosen(WidgetTester tester, ClothPart part) => row(tester, part).clothes[row(tester, part).at].name;
  const shown = [ClothPart.top, ClothPart.bottom, ClothPart.shoes];
  Finder shelf(ClothPart part) => find.byWidgetPredicate((w) => w is ShelfRow && w.part == part);

  testWidgets('die Knöpfe gehen bis zum letzten Teil und zurück', (tester) async {
    await have(tester, ['T-Shirt', 'Top', 'Bluse', 'Shorts']);
    await open(tester);
    final first = chosen(tester, ClothPart.top);
    IconButton button(String tip) => tester.widget(
      find.widgetWithIcon(IconButton, switch (tip) {
        'zurück' => Icons.chevron_left_rounded,
        _ => Icons.chevron_right_rounded,
      }).first,
    );
    expect(button('zurück').onPressed, isNull);
    await tap(tester, find.byTooltip('Nächstes Oberteil'));
    await tap(tester, find.byTooltip('Nächstes Oberteil'));
    expect(row(tester, ClothPart.top).at, 2);
    expect(button('weiter').onPressed, isNull);
    await tap(tester, find.byTooltip('Voriges Oberteil'));
    await tap(tester, find.byTooltip('Voriges Oberteil'));
    expect(chosen(tester, ClothPart.top), first);
    // bei einem einzigen Teil gibt es nichts zu blättern
    expect(find.byTooltip('Nächste Hose'), findsNothing);
  });

  testWidgets('zwei schnelle Tipps zählen beide', (tester) async {
    await have(tester, ['T-Shirt', 'Top', 'Bluse', 'Shorts']);
    await open(tester);
    await tester.tap(find.byTooltip('Nächstes Oberteil'));
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(find.byTooltip('Nächstes Oberteil'));
    await settled(tester, db);
    expect(row(tester, ClothPart.top).at, 2);
    final pages = tester.widget<PageView>(find.descendant(of: shelf(ClothPart.top), matching: find.byType(PageView)));
    expect(pages.controller!.page, 2);
  });

  testWidgets('wischen wählt den Nachbarn, der Name geht mit, die anderen Reihen bleiben', (tester) async {
    await have(tester, ['T-Shirt', 'Top', 'Shorts', 'Rock']);
    await open(tester);
    final (top, bottom) = (chosen(tester, ClothPart.top), chosen(tester, ClothPart.bottom));
    await tester.drag(shelf(ClothPart.top), const Offset(-150, 0));
    await settled(tester, db);
    expect(chosen(tester, ClothPart.top), isNot(top));
    expect(find.text(chosen(tester, ClothPart.top)), findsOneWidget);
    expect(chosen(tester, ClothPart.bottom), bottom);
    // am Ende bleibt die Reihe stehen
    await tester.drag(shelf(ClothPart.top), const Offset(-150, 0));
    await settled(tester, db);
    expect(row(tester, ClothPart.top).at, 1);
    final last = chosen(tester, ClothPart.top);
    await tap(tester, find.text('Habe ich an'));
    expect(await worn(tester), {last, bottom});
  });

  testWidgets('TalkBack: jede Reihe ist ein Regler, hoch und runter wechselt', (tester) async {
    final semantics = tester.ensureSemantics();
    await have(tester, ['Shorts', 'Rock', 'Leggings', 'T-Shirt']);
    await open(tester);
    SemanticsNode node() => tester.getSemantics(shelf(ClothPart.bottom));
    final names = [for (final c in row(tester, ClothPart.bottom).clothes) c.name];
    expect((node().label, node().value), ('Hose', '${names[0]}, 1 von 3'));
    expect(node().flagsCollection.isSlider, isTrue);
    expect((node().increasedValue, node().decreasedValue), ('${names[1]}, 2 von 3', ''));
    Future<void> act(SemanticsAction action) async {
      node().owner!.performAction(node().id, action);
      await settled(tester, db);
    }

    await act(SemanticsAction.increase);
    await act(SemanticsAction.increase);
    expect(node().value, '${names[2]}, 3 von 3');
    expect(node().getSemanticsData().hasAction(SemanticsAction.increase), isFalse);
    await act(SemanticsAction.decrease);
    expect(node().value, '${names[1]}, 2 von 3');
    semantics.dispose();
  });

  testWidgets('„Mischen“ bleibt beim Passenden und sagt an, was jetzt dasteht', (tester) async {
    final semantics = tester.ensureSemantics();
    await have(tester, ['T-Shirt', 'Top', 'Bluse', 'Rollkragen', 'Shorts', 'Rock', 'Jeans']);
    for (var seed = 0; seed < 4; seed++) {
      await open(tester, seed: seed);
      final before = (chosen(tester, ClothPart.top), chosen(tester, ClothPart.bottom));
      tester.takeAnnouncements();
      await tap(tester, find.text('Mischen'));
      final after = (chosen(tester, ClothPart.top), chosen(tester, ClothPart.bottom));
      expect(after, isNot(before));
      expect([after.$1, after.$2], everyElement(isNot(anyOf('Rollkragen', 'Jeans'))));
      expect(tester.takeAnnouncements().single.message, '${after.$1} und ${after.$2}');
    }
    semantics.dispose();
  });

  testWidgets('die Reihe gleitet, bei reduzierter Bewegung springt sie', (tester) async {
    await have(tester, ['T-Shirt', 'Top', 'Shorts']);
    double page() => tester
        .widget<PageView>(find.descendant(of: shelf(ClothPart.top), matching: find.byType(PageView)))
        .controller!
        .page!;
    for (final still in [false, true]) {
      await open(tester, still: still);
      await tester.tap(find.text('Mischen'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      expect(page(), still ? 1 : allOf(greaterThan(0), lessThan(1)), reason: 'reduziert: $still');
      await settled(tester, db);
      expect(page(), 1);
    }
  });

  testWidgets('das Gewählte steht kräftig da, die Nachbarn blass, auch nach dem Wischen', (tester) async {
    await have(tester, ['T-Shirt', 'Top', 'Bluse', 'Shorts']);
    await open(tester);
    double strength(int at) => tester
        .widget<Opacity>(
          find.ancestor(
            of: find.byWidgetPredicate((w) => w is ClothPicture && w.cloth == row(tester, ClothPart.top).clothes[at]),
            matching: find.byType(Opacity),
          ),
        )
        .opacity;
    expect([strength(0), strength(1)], [1, closeTo(0.38, 0.001)]);
    await tester.drag(shelf(ClothPart.top), const Offset(-150, 0));
    await settled(tester, db);
    expect([for (var i = 0; i < 3; i++) strength(i)], [closeTo(0.38, 0.001), closeTo(1, 0.001), closeTo(0.38, 0.001)]);
  });

  testWidgets('weit weg gleitet die Reihe nur das letzte Stück', (tester) async {
    await have(tester, ['Shorts', for (var i = 0; i < 24; i++) 'Shirt $i']);
    for (var seed = 0; seed < 40; seed++) {
      await open(tester, seed: seed);
      await tester.tap(find.text('Mischen'));
      await tester.pump();
      final to = row(tester, ClothPart.top).at;
      if (to < 10) continue;
      await tester.pump();
      final pages = tester
          .widget<PageView>(find.descendant(of: shelf(ClothPart.top), matching: find.byType(PageView)))
          .controller!;
      expect(pages.page, allOf(greaterThanOrEqualTo(to - 3), lessThan(to)));
      await settled(tester, db);
      expect((pages.page, row(tester, ClothPart.top).at), (to, to));
      return;
    }
    fail('nie weit genug gemischt');
  });

  testWidgets('beim Wischen behält jede Reihe ihren Platz', (tester) async {
    await have(tester, ['T-Shirt', 'Top', 'Hemd', 'Shorts', 'Jeans', 'Sneaker', 'Stiefel']);
    await open(tester, occasion: atOffice, rain: true);
    List<double> places() => [for (final part in shown) tester.getRect(shelf(part)).top];
    final before = places();
    for (final tip in ['Nächstes Oberteil', 'Nächste Hose', 'Nächstes Oberteil']) {
      await tap(tester, find.byTooltip(tip));
      expect(places(), [for (final top in before) closeTo(top, 0.1)], reason: tip);
    }
  });

  testWidgets('quer: Kameraloch links, Knöpfe nebeneinander und nicht doppelt eingerückt', (tester) async {
    await have(tester, ['T-Shirt', 'Top', 'Jeans', 'Sneaker']);
    tester.view.padding = const FakeViewPadding(top: 24, left: 32, bottom: 16);
    await open(tester, size: const Size(780, 360));
    final (mix, wear) = (
      tester.getRect(find.widgetWithText(OutlinedButton, 'Mischen')),
      tester.getRect(find.widgetWithText(FilledButton, 'Habe ich an')),
    );
    expect(mix.center.dy, wear.center.dy);
    expect(mix.left, tester.getRect(find.widgetWithText(ChoiceChip, 'Darüber')).left);
    expect(tester.getRect(find.byTooltip('Voriges Oberteil')).left, greaterThan(32));
  });

  testWidgets('leere Reihen sagen, ob nichts da ist oder alles in der Wäsche', (tester) async {
    await have(tester, ['T-Shirt', 'Shorts']);
    await tester.runAsync(() async {
      final shorts = (await db.liveClothes()).firstWhere((c) => c.name == 'Shorts');
      await db.markClothes([shorts.id], day, ClothAct.basket);
    });
    await open(tester);
    expect(find.text('Alle Hosen sind in der Wäsche.'), findsOneWidget);
    expect(find.text('Noch keine Schuhe eingetragen.'), findsOneWidget);
    // ohne Hose lässt sich nichts speichern, anziehen schon
    expect(tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Speichern')).onPressed, isNull);
    await takePicture(tester, 'reihen_leer');
    await tap(tester, find.text('Habe ich an'));
    expect(back, isNotNull);
  });

  testWidgets('was er anhat, steht zuerst da; das Mitgebrachte ersetzt nur seinen Platz', (tester) async {
    await have(
      tester,
      ['T-Shirt', 'Top', 'Shorts', 'Jeans', 'Hoodie', 'Mütze', 'Schal'],
      worn: ['T-Shirt', 'Jeans', 'Mütze'],
    );
    await open(tester, brought: ['Top']);
    expect((chosen(tester, ClothPart.top), chosen(tester, ClothPart.bottom)), ('Top', 'Jeans'));
    expect(chosen(tester, ClothPart.extra), 'Mütze');
    await tap(tester, find.text('Habe ich an'));
    expect(await worn(tester), {'Top', 'Jeans', 'Mütze'});
    await tester.runAsync(() => back!());
    expect(await worn(tester), {'T-Shirt', 'Jeans', 'Mütze'});
  });

  testWidgets('je mitgebrachtem Zubehör eine Reihe', (tester) async {
    await have(tester, ['T-Shirt', 'Shorts', 'Mütze', 'Schal', 'Handschuhe'], worn: ['Mütze']);
    await open(tester, brought: ['Schal']);
    expect(shelf(ClothPart.extra), findsNWidgets(2));
    await tap(tester, find.text('Zubehör'));
    expect(shelf(ClothPart.extra), findsNothing);
    await tap(tester, find.text('Habe ich an'));
    expect(await worn(tester), {'T-Shirt', 'Shorts'});
  });

  testWidgets('zwei Zubehör-Reihen zeigen nie dasselbe Teil', (tester) async {
    await have(tester, ['T-Shirt', 'Shorts', 'Mütze', 'Schal', 'Handschuhe', 'Gürtel'], worn: ['Mütze']);
    await tester.runAsync(() async {
      final belt = (await db.liveClothes()).firstWhere((c) => c.name == 'Gürtel');
      await db.changeCloth(belt.id, const ClothesCompanion(part: Value(ClothPart.extra)));
    });
    await open(tester, brought: ['Schal']);
    List<ShelfRow> extras() => tester.widgetList<ShelfRow>(shelf(ClothPart.extra)).toList();
    List<String> names() => [for (final r in extras()) r.clothes[r.at].name];
    final start = names();
    expect(start.toSet(), {'Mütze', 'Schal'});
    for (final on in [true, false]) {
      for (var i = 0; i < 3; i++) {
        final before = names();
        final first = extras().first;
        final to = first.at + (on ? 1 : -1);
        if (to < 0 || to >= first.clothes.length) break;
        first.onAt!(to);
        await settled(tester, db);
        expect(names().toSet(), hasLength(2));
        expect(names().last, before.last);
        expect({for (final c in extras().first.clothes) c.name}, isNot(contains(before.last)));
      }
    }
    for (var i = 0; i < 6; i++) {
      final before = names().toSet();
      await tap(tester, find.text('Mischen'));
      expect(names().toSet(), hasLength(2));
      expect(names().toSet(), isNot(before));
    }
  });

  testWidgets('Zuhause stehen Schuhe erst da, wenn welche mitkommen oder der Schalter an ist', (tester) async {
    await have(tester, ['T-Shirt', 'Shorts', 'Sandalen']);
    await open(tester, occasion: atHome);
    expect(shelf(ClothPart.shoes), findsNothing);
    await tap(tester, find.text('Speichern'));
    final kept = (await tester.runAsync(db.liveMatches))!.single;
    expect(matchPieces(kept), hasLength(2));
    await tap(tester, find.widgetWithText(ChoiceChip, 'Schuhe'));
    expect(shelf(ClothPart.shoes), findsOneWidget);

    await open(tester, occasion: atHome, brought: ['Sandalen']);
    expect(shelf(ClothPart.shoes), findsOneWidget);

    await open(tester);
    expect(shelf(ClothPart.shoes), findsOneWidget);
    await tap(tester, find.widgetWithText(ChoiceChip, 'Schuhe'));
    await tap(tester, find.text('Habe ich an'));
    expect(await worn(tester), {'T-Shirt', 'Shorts'});
  });

  testWidgets('die Schalter blenden Reihen ein, ein Kleid ersetzt Oberteil und Hose', (tester) async {
    await have(tester, ['T-Shirt', 'Shorts', 'Hoodie', 'Regenjacke', 'Kleid', 'Sandalen']);
    await open(tester);
    expect(
      [for (final r in tester.widgetList<ShelfRow>(find.byType(ShelfRow))) r.part],
      [ClothPart.top, ClothPart.bottom, ClothPart.shoes],
    );
    await tap(tester, find.text('Darüber'));
    await tap(tester, find.text('Jacke'));
    expect(find.byType(ShelfRow, skipOffstage: false), findsNWidgets(5));
    await tap(tester, find.widgetWithText(ChoiceChip, 'Kleid'));
    expect([shelf(ClothPart.top), shelf(ClothPart.bottom)], everyElement(findsNothing));
    await tap(tester, find.text('Habe ich an'));
    expect(await worn(tester), {'Kleid', 'Hoodie', 'Regenjacke', 'Sandalen'});
  });

  testWidgets('ohne Kleid im Schrank gibt es den Schalter nicht', (tester) async {
    await have(tester, ['T-Shirt', 'Shorts']);
    await open(tester);
    expect(find.text('Kleid'), findsNothing);
    await tap(tester, find.text('Zubehör'));
    expect(find.text('Noch kein Zubehör eingetragen.'), findsOneWidget);
  });

  testWidgets('„Speichern“ mit Rückgängig, ein zweites Mal sagt es nur', (tester) async {
    await have(tester, ['T-Shirt', 'Shorts']);
    await open(tester);
    Future<List<MatchRow>> saved() async => (await tester.runAsync(db.liveMatches))!;
    await tap(tester, find.text('Speichern'));
    expect(find.text('Outfit gespeichert.'), findsOneWidget);
    expect(((await saved()).single.why, (await saved()).single.style), ('', null));
    await tap(tester, find.text('Rückgängig'));
    expect(await saved(), isEmpty);
    await tap(tester, find.text('Speichern'));
    await tap(tester, find.text('Speichern'));
    expect(find.text('Das ist schon gespeichert.'), findsOneWidget);
    expect(await saved(), hasLength(1));
  });

  testWidgets('scheitert das Eintragen, bleibt die Seite mit einem Satz stehen', (tester) async {
    await have(tester, ['T-Shirt', 'Shorts']);
    await open(tester);
    await tester.runAsync(
      () =>
          db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON clothes_log BEGIN SELECT RAISE(ABORT, 'voll'); END"),
    );
    await tap(tester, find.text('Habe ich an'));
    expect(find.text(notSaved), findsOneWidget);
    expect(find.byType(CombineScreen), findsOneWidget);
  });

  testWidgets('Satz fürs Büro und Schirm gehen mit der Wahl mit', (tester) async {
    await have(tester, ['Hoodie', 'Hemd', 'Stoffhose', 'Regenjacke']);
    await open(tester, feel: ClothFeel.mild, rain: true, occasion: atOffice);
    expect(find.text('Passt fürs Büro.'), findsOneWidget);
    expect(find.text('Regen angesagt. Nimm einen Schirm mit.'), findsOneWidget);
    await tap(tester, find.text('Darüber'));
    await tap(tester, find.text('Jacke'));
    expect(find.text('Fürs Büro eher zu entspannt: Hoodie.'), findsOneWidget);
    expect(find.textContaining('Schirm'), findsNothing);
  });

  for (final (name, scale, look, size) in [
    ('hell', 1.0, Brightness.light, const Size(360, 780)),
    ('dunkel', 1.0, Brightness.dark, const Size(360, 780)),
    ('200', 2.0, Brightness.light, const Size(360, 780)),
    ('klein', 1.0, Brightness.light, const Size(360, 640)),
    ('quer', 1.0, Brightness.light, const Size(780, 360)),
  ]) {
    testWidgets('Bild, Tippflächen und Kontrast, $name', (tester) async {
      final semantics = tester.ensureSemantics();
      await have(tester, [
        'T-Shirt',
        'Donaudampfschifffahrtsgesellschaftsshirt',
        'Hemd',
        'Jeans',
        'Stoffhose',
        'Hoodie',
        'Wollpullover',
        'Sneaker',
        'Halbschuhe',
      ]);
      await open(tester, scale: scale, look: look, size: size, feel: ClothFeel.cool, brought: ['Wollpullover', 'Hemd']);
      expect(tester.takeException(), isNull);
      await takePicture(tester, 'reihen_$name');
      // mit großer Schrift rollen die beiden Knöpfe mit
      await tester.ensureVisible(find.text('Speichern'));
      await tester.pumpAndSettle();
      await takePicture(tester, 'reihen_${name}_unten');
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await expectLater(tester, meetsGuideline(bigText));
      await tap(tester, find.text('Mischen'));
      expect(tester.takeException(), isNull);
      semantics.dispose();
    });
  }
}
