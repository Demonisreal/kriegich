import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/plants.dart';
import 'package:schritt/features/plants/plant_row.dart';
import 'package:schritt/features/plants/plants.dart';
import 'package:schritt/features/plants/plants_screen.dart';
import 'package:schritt/features/shell/camera_screen.dart';
import 'package:schritt/features/shell/own_photo.dart';
import 'package:schritt/features/wake/lens.dart';
import 'package:schritt/src/rust/api/plants.dart';
import 'package:schritt/features/today/today.dart' show daysBefore;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final kinds = PlantKinds.read(File('assets/plants/de.json').readAsStringSync());
  late AppDb db;
  late Directory dir;
  late String day;
  var help = 0;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    lensCloser.forget();
    help = 0;
    dir = Directory.systemTemp.createTempSync('schritt_pflanzen_');
    db = await bareDb(dir: dir);
    await db.savePrefs(SettingsCompanion(timeZone: Value(noonZone()), plantsOn: const Value(true)));
    day = await db.today();
  });
  tearDown(() async {
    await db.close();
    dir.deleteSync(recursive: true);
  });

  Future<String> add(String name, {String? watered, String place = '', String? photo}) {
    final kind = kinds.named(name);
    return db.addPlant(
      PlantsCompanion(
        name: Value(name),
        species: Value(kind?.name),
        light: Value(kind?.light ?? ''),
        place: Value(place),
        photo: Value(photo),
        addedDay: Value(daysBefore(day, 60)),
      ),
      watered: watered,
    );
  }

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  Future<T> read<T>(WidgetTester tester, Future<T> Function() from) async {
    late T got;
    await tester.runAsync(() async => got = await from());
    return got;
  }

  Future<void> open(
    WidgetTester tester, {
    double scale = 1,
    Brightness look = Brightness.light,
    Size size = const Size(360, 2800),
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
        home: PlantsScreen(
          db: db,
          kit: PhotoKit(waker: FakeWaker(), lens: FakeLens.new, shrink: (jpeg, _) async => jpeg),
          onHelp: () => help++,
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

  Future<void> full(WidgetTester tester, String table, String on) => tester.runAsync(
    () => db.customStatement("CREATE TRIGGER voll BEFORE $on ON $table BEGIN SELECT RAISE(ABORT, 'voll'); END"),
  );
  Future<void> space(WidgetTester tester) => tester.runAsync(() => db.customStatement('DROP TRIGGER voll'));

  testWidgets('leer, dann eine Art mit einem Tipp und „Vor ein paar Tagen“', (tester) async {
    await open(tester);
    expect(find.text('Noch keine'), findsOneWidget);
    expect(find.bySemanticsLabel('Pflanze anlegen'), findsOneWidget);
    await takePicture(tester, 'pflanzen_leer');
    await tap(tester, find.text('Pflanze'));
    await tap(tester, find.text('Einblatt'));
    expect(find.text('Giftig für Katzen, Hunde und Menschen.'), findsOneWidget);
    await tap(tester, find.text('Vor ein paar Tagen'));
    await tap(tester, find.text('Küche'));
    await tap(tester, find.text('Wie oft gießen'));
    expect(find.text('etwa alle 5 Tage'), findsOneWidget);
    await takePicture(tester, 'pflanzen_neu');
    await tap(tester, find.text('Speichern'));
    final plant = (await read(tester, db.livePlants)).single;
    expect((plant.name, plant.species, plant.place), ('Einblatt', 'Einblatt', 'Küche'));
    expect((plant.summerDays, plant.winterDays), (5, 8));
    final [event] = await read(tester, db.plantEvents);
    expect((event.day, event.what), (daysBefore(day, 3), PlantAct.watered));
    expect(find.text('Alle versorgt'), findsOneWidget);
    await tap(tester, find.text('Rückgängig'));
    expect(await read(tester, db.livePlants), isEmpty);
  });

  testWidgets('eigene Tage bleiben, wenn danach eine Art gewählt wird', (tester) async {
    await open(tester);
    await tap(tester, find.text('Pflanze'));
    await tap(tester, find.text('Wie oft gießen'));
    await tap(tester, find.byTooltip('Im Sommer öfter'));
    await tap(tester, find.text('Kaktus'));
    await tap(tester, find.text('Speichern'));
    final plant = (await read(tester, db.livePlants)).single;
    expect((plant.summerDays, plant.winterDays), (6, 42));
  });

  testWidgets('eigene Tage gelten je Jahreszeit, die andere folgt der Art und geht mit ihr zurück', (tester) async {
    await open(tester);
    await tap(tester, find.text('Pflanze'));
    await tap(tester, find.text('Wie oft gießen'));
    await tap(tester, find.text('Kaktus'));
    await tap(tester, find.byTooltip('Im Sommer öfter'));
    expect(find.text('etwa alle 13 Tage'), findsOneWidget);
    expect(find.text('etwa alle 42 Tage'), findsOneWidget);
    await tap(tester, find.widgetWithText(ChoiceChip, 'Kaktus'));
    expect(find.text('etwa alle 13 Tage'), findsOneWidget);
    expect(find.text('etwa alle 14 Tage'), findsOneWidget);
  });

  testWidgets('Wasserbedarf: aus der Liste leer, von Hand wählbar, zurück auf leer, eine andere Art löscht ihn', (
    tester,
  ) async {
    await open(tester);
    await tap(tester, find.text('Pflanze'));
    await tap(tester, find.text('Kaktus'));
    await tap(tester, find.text('Speichern'));
    Future<String?> water() async => (await read(tester, db.livePlants)).single.water;
    expect(await water(), isNull);
    expect(find.textContaining('Wasserbedarf'), findsNothing);

    Future<void> change(String word) async {
      await tap(tester, find.text('Ändern'));
      await tap(tester, find.text('Wie oft gießen'));
      await tap(tester, find.widgetWithText(ChoiceChip, word));
      await tap(tester, find.text('Speichern'));
    }

    await change('Wenig');
    expect(await water(), 'wenig');
    expect(find.textContaining('Wasserbedarf: wenig.'), findsOneWidget);
    await tap(tester, find.text('Rückgängig'));
    expect(await water(), isNull);
    await change('Viel');
    await change('Weiß ich nicht');
    expect(await water(), isNull);

    await change('Wenig');
    for (final (name, kept) in [('Kaktus Bad', 'wenig'), ('Basilikum', null)]) {
      await tap(tester, find.text('Ändern'));
      await tester.enterText(find.byType(TextField).first, name);
      await tap(tester, find.text('Speichern'));
      expect(await water(), kept, reason: name);
    }
  });

  testWidgets('eigener Name behauptet nichts, ohne Namen fehlt etwas', (tester) async {
    await open(tester);
    await tap(tester, find.text('Pflanze'));
    await tap(tester, find.text('Speichern'));
    expect(find.text('Gib der Pflanze noch einen Namen.'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'Fensterpflanze');
    await tester.pump();
    expect(find.text('Ob sie giftig ist, ist nicht belegt.'), findsOneWidget);
    await full(tester, 'plants', 'INSERT');
    await tap(tester, find.text('Speichern'));
    expect(find.text(notSaved), findsOneWidget);
    expect(find.text('Fensterpflanze'), findsOneWidget);
    await space(tester);
    await tap(tester, find.text('Speichern'));
    expect(find.text('Mal nach „Fensterpflanze“ schauen'), findsOneWidget);
  });

  testWidgets('Mal fühlen: höchstens fünf, „Alle gegossen“ meint nur die sichtbaren, mit Rückgängig', (tester) async {
    await tester.runAsync(() async {
      for (var i = 0; i < 9; i++) {
        await add('Topf $i');
      }
    });
    await open(tester, size: const Size(360, 4200));
    expect(find.text('Ist die Erde oben trocken?'), findsNWidgets(5));
    expect(find.text('und 4 weitere'), findsOneWidget);
    await tap(tester, find.text('Alle gegossen'));
    expect(await read(tester, db.plantEvents), hasLength(5));
    expect(find.text('Ist die Erde oben trocken?'), findsNWidgets(4));
    await tap(tester, find.text('Rückgängig'));
    expect(await read(tester, db.plantEvents), isEmpty);
  });

  testWidgets('Doppeltipp auf „Gegossen“ trifft nicht auch die nächste Pflanze', (tester) async {
    await tester.runAsync(() async {
      await add('Topf 1');
      await add('Topf 2');
    });
    await open(tester);
    final at = tester.getCenter(find.text('Gegossen').first);
    await tester.tapAt(at);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
    await tester.pump();
    await tester.tapAt(at);
    await settle(tester);
    expect(await read(tester, db.plantEvents), hasLength(1));
  });

  testWidgets('nach der Tagesgrenze steht das Datum da und „Gegossen“ geht wieder', (tester) async {
    await tester.runAsync(() async {
      // die Zone steht auf Mittag, mit Tagesbeginn 13 Uhr ist noch gestern
      await db.savePrefs(const SettingsCompanion(dayStartMin: Value(13 * 60)));
      await add('Monstera', watered: await db.today());
    });
    await open(tester);
    expect(find.text('heute gegossen'), findsOneWidget);
    expect(find.text('Gegossen'), findsNothing);
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(dayStartMin: Value(4 * 60))));
    await settle(tester);
    expect(find.textContaining('zuletzt gegossen am'), findsOneWidget);
    expect(find.text('Gegossen'), findsOneWidget);
  });

  testWidgets('„Noch feucht“ nimmt sie aus der Liste, scheitert es, bleibt sie', (tester) async {
    await tester.runAsync(() => add('Monstera'));
    await open(tester);
    expect(find.text('Alle gegossen'), findsNothing);
    await full(tester, 'plant_log', 'INSERT');
    await tap(tester, find.text('Noch feucht'));
    expect(find.text(notSaved), findsOneWidget);
    expect(find.text('Mal fühlen'), findsOneWidget);
    await space(tester);
    await tap(tester, find.text('Noch feucht'));
    expect(find.text('Mal fühlen'), findsNothing);
    expect(find.text('Noch feucht: Monstera'), findsOneWidget);
  });

  testWidgets('„Sieht nicht gut aus“ zeigt den Rat und nimmt ihn beim zweiten Tipp zurück', (tester) async {
    const gelb =
        'Oft ist es zu viel Wasser, manchmal zu wenig. Fühl in den Topf. Ein einzelnes altes Blatt unten ist meist normal.';
    await tester.runAsync(() => add('Monstera', watered: day));
    await open(tester);
    await tap(tester, find.text('Ändern'));
    await tap(tester, find.text('Gelbe Blätter'));
    expect(find.text(gelb), findsOneWidget);
    await takePicture(tester, 'pflanzen_aendern');
    expect((await read(tester, db.plantEvents)).last.note, 'Gelbe Blätter');
    await tap(tester, find.text('Gelbe Blätter'));
    expect(find.text(gelb), findsNothing);
    expect(await read(tester, db.plantEvents), hasLength(1));
  });

  testWidgets('der Rat passt zur Art', (tester) async {
    await tester.runAsync(() => add('Orchidee', watered: day));
    await open(tester);
    await tap(tester, find.text('Ändern'));
    await tap(tester, find.text('Hängende Blätter'));
    expect(find.text('Schau nach den Wurzeln. Sind sie braun und weich, war es zu nass.'), findsOneWidget);
  });

  testWidgets('eine später gewählte Art bringt ihre Tage mit, eigene bleiben', (tester) async {
    Future<(int, int)> renamed(String to) async {
      await open(tester);
      await tap(tester, find.text('Ändern'));
      await tester.enterText(find.byType(TextField).first, to);
      await tap(tester, find.text('Speichern'));
      final plant = (await read(tester, db.livePlants)).single;
      // ohne Seite, die beim Schreiben mitlädt
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => db.dropPlant(plant.id));
      return (plant.summerDays, plant.winterDays);
    }

    await tester.runAsync(() => add('Fensterpflanze', watered: day));
    expect(await renamed('Kaktus'), (14, 42));

    await tester.runAsync(() async {
      final id = await add('Fensterpflanze', watered: day);
      await db.changePlant(id, const PlantsCompanion(summerDays: Value(6)), day);
    });
    expect(await renamed('Kaktus'), (6, 42));

    // ein eigener Name nimmt dem Kaktus seine Tage nicht
    await tester.runAsync(() async {
      final id = await add('Kaktus', watered: day);
      await db.changePlant(id, const PlantsCompanion(summerDays: Value(14), winterDays: Value(42)), day);
    });
    expect(await renamed('Stachel'), (14, 42));

    // die Tage vom Kaktus sind keine selbst eingestellten
    await tester.runAsync(
      () => db.addPlant(
        PlantsCompanion(
          name: const Value('Stachel'),
          summerDays: const Value(14),
          winterDays: const Value(42),
          addedDay: Value(day),
        ),
      ),
    );
    expect(await renamed('Basilikum'), (2, 2));
  });

  testWidgets('neues Foto steht neben dem letzten, nach dem Speichern bleiben beide', (tester) async {
    File('${dir.path}/photos/plants/alt.jpg')
      ..createSync(recursive: true)
      ..writeAsBytesSync([1]);
    await tester.runAsync(() => add('Monstera', watered: day, photo: 'photos/plants/alt.jpg'));
    await open(tester);
    await tap(tester, find.text('Ändern'));
    await tester.tap(find.text('Neues Foto'));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.byType(Shutter));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await settle(tester);
    expect(find.text('Neu'), findsOneWidget);
    for (final photo in tester.widgetList<OwnPhoto>(find.byType(OwnPhoto))) {
      expect(photo.whole, isTrue);
    }
    await tap(tester, find.text('Speichern'));
    expect(Directory('${dir.path}/photos/plants').listSync(), hasLength(2));
    expect((await read(tester, db.livePlants)).single.photo, isNot('photos/plants/alt.jpg'));
  });

  testWidgets('löschen ohne Vorwurf, mit Rückgängig', (tester) async {
    await tester.runAsync(() => add('Monstera', watered: day));
    await open(tester);
    await tap(tester, find.text('Ändern'));
    await tap(tester, find.text('Pflanze löschen'));
    expect(find.text('Gelöscht: Monstera'), findsOneWidget);
    expect(await read(tester, db.livePlants), isEmpty);
    await tap(tester, find.text('Rückgängig'));
    expect(find.text('Alle versorgt'), findsOneWidget);
  });

  testWidgets('Hilfe geht auf, aus zeigt nur den Schalter', (tester) async {
    await tester.runAsync(() => add('Monstera', watered: day));
    await open(tester);
    await tap(tester, find.text('Hilfe'));
    expect(help, 1);
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(plantsOn: Value(false))));
    await settle(tester);
    expect(find.text('Alle Pflanzen'), findsNothing);
    expect(find.byType(Switch), findsOneWidget);
  });

  testWidgets('Zeile für „Heute“: ein Doppeltipp gleich nach dem Erscheinen zählt nicht', (tester) async {
    final taps = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(
          body: PlantRow(
            ask: const (count: 1, name: 'Monstera'),
            onShow: () => taps.add('zeigen'),
            onDismiss: () => taps.add('nein'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Nein danke'));
    expect(taps, isEmpty);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Ansehen'));
    await tester.tap(find.text('Nein danke'));
    expect(taps, ['zeigen', 'nein']);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(textContrastGuideline));
  });

  testWidgets('hell, dunkel, 200 %, lange Namen: nichts läuft über, Kontrast und Tippflächen stimmen', (tester) async {
    await tester.runAsync(() async {
      await add('Monstera', place: 'Wohnzimmer');
      await add('Basilikum', place: 'Fensterbank', watered: daysBefore(day, 4));
      await add('Grünlilie', place: 'Bad', watered: daysBefore(day, 1));
      await add('Sommerblumenzwiebelgewächs vom Balkon', watered: day);
    });
    for (final (name, scale, look, size) in [
      ('pflanzen_hell', 1.0, Brightness.light, const Size(360, 2000)),
      ('pflanzen_dunkel', 1.0, Brightness.dark, const Size(360, 2000)),
      ('pflanzen_200', 2.0, Brightness.light, const Size(360, 4800)),
    ]) {
      await open(tester, scale: scale, look: look, size: size);
      expect(tester.takeException(), isNull, reason: name);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      await takePicture(tester, name);
      await tap(tester, find.text('Ändern').first);
      await tap(tester, find.text('Wie oft gießen'));
      expect(tester.takeException(), isNull, reason: name);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await takePicture(tester, '${name}_editor');
    }
  });
}
