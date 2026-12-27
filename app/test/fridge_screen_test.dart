import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/fridge.dart';
import 'package:schritt/data/purchases.dart';
import 'package:schritt/data/stash.dart';
import 'package:schritt/features/fridge/fridge.dart';
import 'package:schritt/features/fridge/fridge_dish.dart';
import 'package:schritt/features/fridge/fridge_screen.dart';
import 'package:schritt/features/shell/suggestions.dart';
import 'package:schritt/features/stash/stash_screen.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/src/rust/api/food.dart' show Effort;
import 'package:schritt/src/rust/api/fridge.dart' show RawMeat;
import 'package:schritt/src/rust/api/shop.dart' show Aisle;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';
import 'pictures.dart';

const day = '2027-01-12';

void main() {
  late DatedDb db;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    rootBundle.clear();
    db = await dbOn(day);
    await db.savePrefs(const SettingsCompanion(foodOn: Value(true), stashOn: Value(true), fridgeOn: Value(true)));
  });
  tearDown(() => db.close());

  Future<T> run<T>(WidgetTester tester, Future<T> Function() then) async => (await tester.runAsync(then)) as T;

  Future<String> had(String name, int ago, {Aisle? aisle}) async {
    await db.putOnList([(name: name, amount: null, unit: null, kind: GroceryKind.food, line: null)]);
    final (row, g) = (await db.shoppingList()).firstWhere((r) => r.$2.name == name);
    await db.deleteItem(row.id);
    if (aisle != null) {
      await (db.update(db.groceries)..where((t) => t.id.equals(g.id))).write(GroceriesCompanion(aisle: Value(aisle)));
    }
    await db
        .into(db.purchases)
        .insert(
          PurchasesCompanion.insert(id: newId(), groceryId: g.id, day: daysBefore(day, ago), updatedAt: DateTime.now()),
        );
    return g.id;
  }

  Future<void> freeze(String name, int ago, {String? groceryId, String? dishId}) => db.putAway(
    StashItemsCompanion(
      name: Value(name),
      kind: const Value(StashKind.food),
      place: const Value(StashPlace.freezer),
      sinceDay: Value(daysBefore(day, ago)),
      groceryId: Value(groceryId),
      dishId: Value(dishId),
    ),
  );

  Future<String> dish(String name, String lines, {Effort effort = Effort.cook, String steps = ''}) =>
      db.saveDish(DishesCompanion(name: Value(name), effort: Value(effort), steps: Value(steps)), lines);

  Future<void> usual() async {
    for (final (name, ago) in [('Eier', 2), ('Butter', 20), ('Brot', 1), ('Milch', 2), ('Kartoffeln', 20)]) {
      await had(name, ago);
    }
    await had('Quark', 6);
  }

  Future<void> show(
    WidgetTester tester, {
    Brightness look = Brightness.light,
    double scale = 1,
    Size size = const Size(360, 3200),
    bool quiet = false,
    bool settle = true,
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    final today = !quiet
        ? null
        : await run(tester, () async {
            await db.setGoal(1, daysBefore(day, 1));
            await db.addTokenEvent(TokenKind.quiet, forDay: day, onDay: day);
            return loadToday(db, day);
          });
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        debugShowCheckedModeBanner: false,
        theme: buildTheme(look),
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: FridgeScreen(db: db, live: ValueNotifier(today)),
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

  // eine offene Seite lüde dazwischen in der stehenden Zeit des Tests und sperrte die Datenbank
  Future<void> leave(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await settled(tester, db);
    rootBundle.clear();
  }

  Finder chip(String label) => find.widgetWithText(PickChip, label);
  bool on(WidgetTester tester, String label) => tester.widget<PickChip>(chip(label).first).selected;
  List<String> dishes(WidgetTester tester) => [
    for (final row in tester.widgetList<FridgeDishRow>(find.byType(FridgeDishRow))) row.fit.name,
  ];
  Finder inRow(String name, Finder f) =>
      find.descendant(of: find.byWidgetPredicate((w) => w is FridgeDishRow && w.fit.name == name), matching: f);
  Future<List<(PlanDay, Dish)>> plan(WidgetTester tester) => run(tester, () => db.planBetween(day, day));
  Future<List<String>> list(WidgetTester tester) =>
      run(tester, () async => [for (final (_, g) in await db.shoppingList()) g.name]);

  group('Texte', () {
    test('zu rohem Fleisch stehen wortgleich da', () {
      expect(
        rawText('Hackfleisch', RawMeat.mince),
        'Hackfleisch: Schau auf das Verbrauchsdatum. Ist es vorbei, weg damit, auch wenn es gut riecht. Hackfleisch '
        'von der Theke gehört am Kauftag in die Pfanne oder ins Gefrierfach. Bist du unsicher, weg damit.',
      );
      expect(
        rawText('Putenbrust', RawMeat.other),
        'Putenbrust: Schau auf das Verbrauchsdatum. Ist es vorbei, weg damit, auch wenn es gut riecht. Steht keins '
        'drauf und du bist unsicher, auch weg damit.',
      );
      expect(
        thawText('Hackfleisch'),
        'Hackfleisch: Am besten im Kühlschrank auftauen. Ist es schon aufgetaut, gleich ganz durchgaren und nicht '
        'wieder einfrieren. Auftauwasser vorsichtig weggießen, Hände und Flächen gleich reinigen. Bist du unsicher, '
        'weg damit.',
      );
    });

    test('Tage bleiben Tage, auch nach drei Wochen', () {
      expect(
        [
          for (final ago in [0, 1, 25]) boughtOn(daysBefore(day, ago), day),
        ],
        ['heute gekauft', 'gestern gekauft', 'gekauft vor 25 Tagen'],
      );
    });
  });

  testWidgets('beim Öffnen stehen Gerichte ohne einen Tipp da, das Älteste zuerst', (tester) async {
    await run(tester, usual);
    await show(tester);
    expect(dishes(tester), hasLength(3));
    expect(dishes(tester).first, 'Kartoffeln mit Quark');
    expect(inRow('Kartoffeln mit Quark', find.text('Damit wird weg: Quark')), findsOne);
    expect(inRow('Kartoffeln mit Quark', find.text('Fehlt: Schnittlauch')), findsOne);
    expect(inRow('Kartoffeln mit Quark', find.textContaining(fromTemplates)), findsOne);
    expect(find.text('Am längsten da: Quark, gekauft vor 6 Tagen.'), findsOne);
    expect(find.text(fridgeUnsure), findsOne);
    expect(find.widgetWithText(FilledButton, 'Selbst antippen'), findsOne);
    expect(find.text('Kühlschrank fotografieren'), findsNothing);
    await takePicture(tester, 'kuehlschrank-hell');
  });

  testWidgets('solange geladen wird, stehen Kopf und Knopf schon da, ohne Spinner', (tester) async {
    await run(tester, usual);
    await show(tester, settle: false);
    expect(find.text(fridgeHeading), findsWidgets);
    expect(find.text('Selbst antippen'), findsOne);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('Das ist wohl da'), findsNothing);
    await settled(tester, db);
    expect(find.text('Das ist wohl da'), findsOne);
  });

  testWidgets('nichts bekannt: Satz und Chips, ein Tipp reicht', (tester) async {
    await show(tester);
    expect(find.text(fridgeEmpty), findsOne);
    expect(find.text('Das geht damit'), findsNothing);
    expect(find.text('Was soll zuerst weg?'), findsNothing);
    await takePicture(tester, 'kuehlschrank-leer');
    await tap(tester, find.widgetWithText(MarkedChip, 'Brot'));
    expect(on(tester, 'Brot'), isTrue);
    expect(find.text('Das geht damit'), findsOne);
  });

  testWidgets('Vorrat aus und Zuhause leer: kein Hinweis auf Bereiche', (tester) async {
    await run(tester, () => db.savePrefs(const SettingsCompanion(stashOn: Value(false))));
    await show(tester);
    expect(find.text(fridgeEmpty), findsOne);
    expect(find.textContaining('Vorrat'), findsNothing);
  });

  testWidgets('nichts passt', (tester) async {
    await run(tester, () => had('Kaugummi', 1));
    await show(tester);
    expect(find.text(fridgeNothing), findsOne);
    expect(find.text('Selbst antippen'), findsOne);
  });

  testWidgets('Haken weg und wieder da rechnet mit, „Zuhause“ bleibt', (tester) async {
    await run(tester, usual);
    await show(tester);
    await tap(tester, chip('Quark').first);
    expect(on(tester, 'Quark'), isFalse);
    expect(dishes(tester), isNot(contains('Kartoffeln mit Quark')));
    expect([for (final t in (await run(tester, db.homePage)).things) t.grocery.name], contains('Quark'));
    await tap(tester, chip('Quark').first);
    expect(dishes(tester).first, 'Kartoffeln mit Quark');
  });

  testWidgets('zwei schnelle Tipps gelten beide', (tester) async {
    await run(tester, usual);
    await show(tester);
    await tester.tap(chip('Quark').first);
    await tester.tap(chip('Milch').first);
    await settled(tester, db);
    expect((on(tester, 'Quark'), on(tester, 'Milch')), (false, false));
    final things = (await run(tester, db.fridgeRound))!.things;
    expect(
      {
        for (final t in things)
          if (!t.here) t.name,
      },
      {'Quark', 'Milch'},
    );
  });

  testWidgets('später am Tag steht die Liste noch da, am nächsten fängt sie neu an', (tester) async {
    await run(tester, usual);
    await show(tester);
    await tap(tester, chip('Quark').first);
    await tap(tester, find.text('Selbst antippen'));
    await tester.enterText(find.byType(TextField), 'Feta');
    await tap(tester, find.byTooltip('Ist auch da'));
    expect(on(tester, 'Feta'), isTrue);
    await show(tester);
    expect((on(tester, 'Quark'), on(tester, 'Feta')), (false, true));
    db.day = nextDay(day);
    await show(tester);
    expect(on(tester, 'Quark'), isTrue);
    expect(chip('Feta'), findsNothing);
  });

  testWidgets('Rohes fragt nach und bringt seinen Satz gleich mit', (tester) async {
    await run(tester, () async {
      final mince = await had('Hackfleisch', 6);
      await freeze('Hackfleisch', 25, groceryId: mince);
      await had('Lachs', 25, aisle: Aisle.frozen);
      await had('Reis', 25);
    });
    await show(tester);
    expect(find.text('Noch da?'), findsOne);
    expect(on(tester, 'Hackfleisch, im Gefrierfach'), isTrue);
    expect(on(tester, 'Hackfleisch, gekauft vor 6 Tagen'), isFalse);
    expect(on(tester, 'Lachs, gekauft vor 25 Tagen. Noch gefroren?'), isFalse);
    expect(find.text(rawText('Hackfleisch', RawMeat.mince)), findsOne);
    await takePicture(tester, 'kuehlschrank-roh');
  });

  testWidgets('je Gericht der Satz zu dem, was roh ist, gefroren oder frisch', (tester) async {
    await run(tester, () async {
      await dish('Hackpfanne', '400 g Hackfleisch\nReis');
      await dish('Putenreis', 'Putenbrust\nReis');
      await dish('Spinatreis', 'Blattspinat\nReis');
      await had('Reis', 25);
      await had('Putenbrust', 0);
      await freeze('Hackfleisch', 25);
      await freeze('Blattspinat', 9);
    });
    await show(tester);
    expect(inRow('Hackpfanne', find.text(thawText('Hackfleisch'))), findsOne);
    expect(inRow('Hackpfanne', find.textContaining('Muss noch auftauen')), findsNothing);
    expect(inRow('Putenreis', find.text(rawText('Putenbrust', RawMeat.other))), findsOne);
    expect(inRow('Spinatreis', find.text('Muss noch auftauen: Blattspinat')), findsOne);
  });

  testWidgets('„Das mache ich“ plant, fragt nach dem Fehlenden und nimmt alles zurück', (tester) async {
    await run(tester, usual);
    await show(tester);
    const name = 'Kartoffeln mit Quark';
    final before = dishes(tester);
    await tap(tester, inRow(name, find.text('Das mache ich')));
    expect([for (final (_, d) in await plan(tester)) d.name], [name]);
    expect(dishes(tester).first, before.first);
    expect(inRow(name, find.text('Steht heute auf dem Plan.')), findsOne);
    expect(find.text('Schnittlauch auf die Einkaufsliste?'), findsOne);
    await takePicture(tester, 'kuehlschrank-geplant');

    await tap(tester, find.text('Auf die Liste'));
    expect(await list(tester), ['Schnittlauch']);
    expect(find.text('Schnittlauch auf die Einkaufsliste?'), findsNothing);

    // die Zeile bleibt stehen, auch wenn neu gerechnet wird
    await tap(tester, chip('Milch').first);
    expect(dishes(tester), contains(name));
    await tap(tester, inRow(name, find.text('Rückgängig')));
    expect(await plan(tester), isEmpty);
    expect(await run(tester, db.liveDishes), isEmpty);
    expect(inRow(name, find.text('Das mache ich')), findsOne);
  });

  testWidgets('ein eigenes Gericht bleibt nach „Rückgängig“ bestehen, „Nein danke“ schreibt nichts', (tester) async {
    await run(tester, () async {
      await usual();
      await dish('Quarkkartoffeln', 'Kartoffeln\nQuark\nKapern');
    });
    await show(tester);
    await tap(tester, inRow('Quarkkartoffeln', find.text('Das mache ich')));
    await tap(tester, find.text('Nein danke'));
    expect(find.text('Kapern auf die Einkaufsliste?'), findsNothing);
    expect(await list(tester), isEmpty);
    await tap(tester, inRow('Quarkkartoffeln', find.text('Rückgängig')));
    expect([for (final d in await run(tester, db.liveDishes)) d.name], ['Quarkkartoffeln']);
  });

  testWidgets('ein Tipp auf einen Chip lädt nicht neu, eine fremde Änderung schon', (tester) async {
    await run(tester, () async {
      await usual();
      await dish('Quarkkartoffeln', 'Kartoffeln\nQuark');
    });
    await show(tester);
    // am Datenstrom vorbei, sichtbar würde es nur durch neues Laden
    await run(tester, () => db.customStatement("UPDATE dishes SET name = 'Umbenannt'"));
    await tap(tester, chip('Milch').first);
    await tap(tester, chip('Butter').first);
    expect((on(tester, 'Milch'), on(tester, 'Butter')), (false, false));
    expect(dishes(tester), allOf(contains('Quarkkartoffeln'), isNot(contains('Umbenannt'))));
    await run(tester, () => dish('Grießbrei', 'Grieß'));
    await settled(tester, db);
    expect(dishes(tester), contains('Umbenannt'));
    expect((on(tester, 'Milch'), on(tester, 'Butter')), (false, false));
  });

  testWidgets('„Rückgängig“ nimmt auch den Einkauf zurück, aber nur einmal', (tester) async {
    await run(tester, usual);
    await show(tester);
    const name = 'Kartoffeln mit Quark';
    await tap(tester, inRow(name, find.text('Das mache ich')));
    await tap(tester, find.text('Auf die Liste'));
    expect(await list(tester), ['Schnittlauch']);
    await tap(tester, inRow(name, find.text('Rückgängig')));
    expect(await list(tester), isEmpty);
    expect(await plan(tester), isEmpty);
    expect(find.byType(SnackBar), findsNothing);

    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1100)));
    await tap(tester, inRow(name, find.text('Das mache ich')));
    await tap(tester, find.text('Auf die Liste'));
    await tap(tester, find.widgetWithText(SnackBarAction, 'Rückgängig'));
    expect(await list(tester), isEmpty);
    await run(
      tester,
      () => db.putOnList([(name: 'Schnittlauch', amount: null, unit: null, kind: GroceryKind.food, line: null)]),
    );
    await tap(tester, inRow(name, find.text('Rückgängig')));
    expect(await list(tester), ['Schnittlauch']);
  });

  testWidgets('scheitern die Kalorien, geht der nächste Tipp trotzdem', (tester) async {
    await run(tester, () async {
      await db.savePrefs(const SettingsCompanion(kcalOn: Value(true)));
      await usual();
      final feta = await had('Feta', 1);
      await dish('Fetateller', 'Feta');
      await db.saveFridgeRound([FridgeThing(id: feta, name: 'Feta', groceryId: feta, here: false)]);
    });
    await show(tester);
    await run(tester, () => db.customStatement('ALTER TABLE ingredients RENAME TO weg'));
    await tap(tester, chip('Feta').first);
    await tap(tester, chip('Milch').first);
    expect((on(tester, 'Feta'), on(tester, 'Milch')), (true, false));
    await run(tester, () => db.customStatement('ALTER TABLE weg RENAME TO ingredients'));
  });

  testWidgets('„Andere“ zeigt die nächsten drei', (tester) async {
    await run(tester, () async {
      await usual();
      await dish('Kartoffelbrei', 'Kartoffeln\nMilch\nButter');
      await dish('Eierkartoffeln', 'Kartoffeln\nEier');
    });
    await show(tester);
    final first = dishes(tester);
    await tap(tester, find.text('Andere'));
    expect(dishes(tester), isNotEmpty);
    expect(dishes(tester).toSet().intersection(first.toSet()), isEmpty);
  });

  testWidgets('nach „Heute geht nichts“ genau eins ohne Kochen, sonst der Satz', (tester) async {
    await run(tester, usual);
    await show(tester, quiet: true);
    expect(dishes(tester), isEmpty);
    expect(find.text(fridgeQuiet), findsOne);
    await leave(tester);
    await run(tester, () async {
      await dish('Brot mit Butter', 'Brot\nButter', effort: Effort.none);
      await dish('Quark mit Brot', 'Quark\nBrot', effort: Effort.none);
    });
    await show(tester, quiet: true);
    expect(dishes(tester), hasLength(1));
    expect(inRow(dishes(tester).single, find.text('Alles da')), findsOne);
  });

  testWidgets('wenig Antrieb wählt kleinen Aufwand vor', (tester) async {
    await run(tester, () async {
      await usual();
      await db
          .into(db.moods)
          .insert(MoodsCompanion.insert(id: 'm', day: day, drive: const Value(2), updatedAt: DateTime.now()));
    });
    await show(tester);
    expect(on(tester, '5 Minuten Arbeit'), isTrue);
    expect(dishes(tester), isNot(contains('Kartoffeln mit Quark')));
  });

  testWidgets('Fertiges steht über den Gerichten und öffnet den Vorrat', (tester) async {
    await run(tester, () async {
      await usual();
      final chili = await db.dish(await dish('Chili', 'Bohnen'));
      await db.freezePot(await db.cook(chili, daysBefore(day, 1)));
    });
    await show(tester);
    expect(find.text('Schon fertig: Chili im Gefrierfach, seit heute.'), findsOne);
    await tap(tester, find.text('Ansehen'));
    expect(find.byType(StashScreen), findsOne);
  });

  testWidgets('Getipptes heißt nur „Noch da“, Rohes und Zutaten fehlen', (tester) async {
    await run(tester, () async {
      await usual();
      await freeze('Hackfleisch', 40);
      await freeze('Bohnen', 35);
    });
    await show(tester);
    expect(find.textContaining('Schon fertig'), findsNothing);
    expect(find.textContaining('Noch da: '), findsNothing);
    await leave(tester);
    await run(tester, () => freeze('Chili', 1));
    await show(tester);
    expect(find.text('Noch da: Chili im Gefrierfach, seit gestern.'), findsOne);
  });

  testWidgets('roher Lachs ist nie fertig, auch wenn ein Gericht so heißt; er ist Zutat und muss auftauen', (
    tester,
  ) async {
    await run(tester, () async {
      await had('Kartoffeln', 5);
      await freeze('Lachs', 30, dishId: await dish('Lachs', 'Lachs\nKartoffeln'));
    });
    await show(tester);
    expect(find.textContaining('Schon fertig'), findsNothing);
    expect(find.textContaining('Noch da: '), findsNothing);
    expect(chip('Lachs, im Gefrierfach'), findsOne);
    expect(inRow('Lachs', find.text(thawText('Lachs'))), findsOne);
  });

  testWidgets('eine Vorlage zeigt Zutaten und Schritte, ohne angelegt zu werden', (tester) async {
    await run(tester, usual);
    await show(tester);
    await tap(tester, inRow('Kartoffeln mit Quark', find.text('Kartoffeln mit Quark')));
    expect(find.text('Zutaten'), findsOne);
    expect(await run(tester, db.liveDishes), isEmpty);
  });

  testWidgets('Nie-Liste: speichert, filtert, und Gemiedenes lässt sich nicht dazutippen', (tester) async {
    await run(tester, usual);
    await show(tester);
    await tap(tester, find.text(neverHeading));
    expect(find.text(neverNoCheck), findsOne);
    await takePicture(tester, 'kuehlschrank-nie');
    await tap(tester, chip('Oliven'));
    await tap(tester, chip('Rosenkohl'));
    await tester.enterText(find.byType(TextField), 'Quark');
    await tap(tester, find.text('Speichern'));
    expect(neverFoods(await run(tester, db.prefs)), ['Oliven', 'Rosenkohl', 'Quark']);
    expect(chip('Quark'), findsNothing);
    expect(dishes(tester), isNot(contains('Kartoffeln mit Quark')));

    await tap(tester, find.text('Selbst antippen'));
    await tester.enterText(find.byType(TextField), 'Oliven');
    await tap(tester, find.byTooltip('Ist auch da'));
    expect(chip('Oliven'), findsNothing);
    expect(find.text('Oliven isst du nie, das lasse ich weg.'), findsOne);
  });

  testWidgets('Haushalt, Mittel und Gemiedenes stehen nirgends zum Antippen', (tester) async {
    await run(tester, () async {
      await db.savePrefs(const SettingsCompanion(foodNever: Value('["Oliven"]')));
      for (final name in ['Spülmittel', 'Ibuprofen', 'Oliven', 'Feta']) {
        await had(name, 90);
      }
    });
    await show(tester);
    expect(find.widgetWithText(MarkedChip, 'Feta'), findsOne);
    await tester.enterText(find.byType(TextField), 'i');
    await tester.pump();
    for (final name in ['Spülmittel', 'Ibuprofen', 'Oliven']) {
      expect(find.text(name), findsNothing, reason: name);
    }
  });

  testWidgets('Speichern schlägt fehl: es bleibt, wie es war', (tester) async {
    await run(tester, usual);
    await show(tester);
    await run(
      tester,
      () => db.customStatement(
        "CREATE TRIGGER kaputt BEFORE INSERT ON fridge_rounds BEGIN SELECT RAISE(ABORT, 'voll'); END",
      ),
    );
    await tap(tester, chip('Quark').first);
    expect(find.text(notSaved), findsOne);
    expect(on(tester, 'Quark'), isTrue);
  });

  testWidgets('aus: der Schalter steht auf der Seite', (tester) async {
    await run(tester, () => db.savePrefs(const SettingsCompanion(fridgeOn: Value(false))));
    expect(await run(tester, () => fridgeStatus(db)), 'Aus');
    await show(tester);
    expect(find.text('Selbst antippen'), findsNothing);
    await tap(tester, find.byType(Switch));
    expect(find.text('Selbst antippen'), findsOne);
    expect(await run(tester, () => fridgeStatus(db)), fridgeAsk);
  });

  testWidgets('TalkBack: Zeile und Chips sagen, was sie bedeuten', (tester) async {
    final semantics = tester.ensureSemantics();
    await run(tester, usual);
    await show(tester);
    expect(find.bySemanticsLabel(RegExp('^Quark, ist da')), findsOne);
    expect(
      find.bySemanticsLabel(RegExp('^Kartoffeln mit Quark. Damit wird weg: Quark. Fehlt: Schnittlauch. ')),
      findsOne,
    );
    for (final heading in ['Das ist wohl da', 'Was soll zuerst weg?', 'Das geht damit']) {
      expect(tester.getSemantics(find.text(heading)), isSemantics(label: heading, isHeader: true));
    }
    semantics.dispose();
  });

  for (final (look, scale) in [(Brightness.light, 1.0), (Brightness.dark, 1.0), (Brightness.light, 2.0)]) {
    testWidgets('Kontrast, Tippflächen und Platz: ${look.name}, ${(scale * 100).round()} %', (tester) async {
      final semantics = tester.ensureSemantics();
      await run(tester, () async {
        await usual();
        await had('Hackfleisch', 5);
      });
      await show(tester, look: look, scale: scale, size: Size(360, scale == 1 ? 3200 : 6400));
      await tap(tester, inRow('Kartoffeln mit Quark', find.text('Das mache ich')));
      expect(tester.takeException(), isNull);
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await takePicture(tester, 'kuehlschrank-${look.name}-${(scale * 100).round()}');
      semantics.dispose();
    });
  }
}
