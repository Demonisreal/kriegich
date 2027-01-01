import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/photo_files.dart';
import 'package:schritt/data/wardrobe.dart';
import 'package:schritt/features/shell/camera_screen.dart';
import 'package:schritt/features/shell/editor_page.dart' show Change;
import 'package:schritt/features/shell/section_page.dart';
import 'package:schritt/features/wake/lens.dart';
import 'package:schritt/features/wardrobe/cloth_editor.dart';
import 'package:schritt/features/wardrobe/cloth_sheet.dart';
import 'package:schritt/features/wardrobe/clothes_view.dart';
import 'package:schritt/features/wardrobe/cut_outs.dart';
import 'package:schritt/features/wardrobe/outfit_picture.dart';
import 'package:schritt/features/wardrobe/wardrobe.dart';
import 'package:schritt/src/rust/api/wardrobe.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/symbols.dart';
import 'package:schritt/theme.dart';

import 'ai_server.dart' show PhotoLens, photo;
import 'fakes.dart';
import 'pictures.dart';

const _channel = MethodChannel('schritt/cutout');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  late Directory dir;
  late CutOuts cuts;
  late List<int> drawnPng;
  // hält das Freistellen fest
  Completer<void>? held;
  var asked = 0;
  var nothing = false;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    final drawing = ui.PictureRecorder();
    Canvas(drawing).drawRect(const Rect.fromLTWH(8, 8, 74, 84), Paint()..color = const Color(0xFF4F7F8A));
    final image = await drawing.endRecording().toImage(90, 100);
    drawnPng = (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
  });
  setUp(() async {
    lensCloser.forget();
    dir = Directory.systemTemp.createTempSync('schritt_sachen_');
    db = await bareDb(dir: dir);
    await db.savePrefs(SettingsCompanion(timeZone: Value(noonZone()), wardrobeOn: const Value(true)));
    cuts = CutOuts(db);
    held = null;
    asked = 0;
    nothing = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (call) async {
      asked++;
      await held?.future;
      final big = (call.arguments as List).last as String;
      if (!nothing) File(big.replaceFirst('.png', '-s.png')).writeAsBytesSync(drawnPng);
      File(big).writeAsBytesSync(nothing ? const [] : drawnPng);
      return nothing ? 'nothing' : 'done';
    });
  });
  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_channel, null);
    await db.close();
    dir.deleteSync(recursive: true);
  });

  Future<ClothRow> add(String name, ClothPart part, {bool shot = false, String? color}) async {
    final id = await db.addCloth(
      clothFrom(
        ownCloth(name, part),
        today: '2026-12-24',
      ).copyWith(color: Value(color), photo: Value(shot ? await PhotoFiles(dir).save(clothPhotos, photo) : null)),
    );
    return (await db.liveClothes()).firstWhere((c) => c.id == id);
  }

  Future<List<ClothRow>> closet(WidgetTester tester) async => (await tester.runAsync(
    () async => [
      await add('Weißes T-Shirt', ClothPart.top, shot: true),
      await add('Oxfordhemd', ClothPart.top, shot: true),
      await add('Streifenshirt', ClothPart.top, shot: true),
      await add('Langes graues Hemd aus Leinen', ClothPart.top),
      await add('Blaue Jeans', ClothPart.bottom, shot: true),
      await add('Übergangsjacke', ClothPart.jacket),
      await add('Schal', ClothPart.extra),
    ],
  ))!;

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  Future<void> until(WidgetTester tester, bool Function() there, String why) async {
    for (var i = 0; i < 60 && !there(); i++) {
      await settle(tester);
    }
    expect(there(), isTrue, reason: why);
  }

  Future<void> pump(
    WidgetTester tester,
    WidgetBuilder home, {
    double scale = 1,
    Brightness look = Brightness.light,
    double height = 1400,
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
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: Scaffold(body: Builder(builder: home)),
      ),
    );
    await settle(tester);
  }

  Finder tile(String heard) => find.bySemanticsLabel(heard);

  group('Raster', () {
    ClothPart? part;
    final opened = <String>[];

    Future<void> open(
      WidgetTester tester,
      List<ClothRow> clothes, {
      Set<int> dirty = const {},
      Set<int> worn = const {},
      double scale = 1,
      Brightness look = Brightness.light,
    }) {
      opened.clear();
      return pump(
        tester,
        (context) => StatefulBuilder(
          builder: (context, setState) => SectionPage(
            title: wardrobeHeading,
            photo: 'kleiderschrank',
            inset: 0,
            children: clothesRows(
              context,
              clothes: clothes,
              cuts: cuts,
              dirty: {for (final i in dirty) clothes[i].id},
              wornToday: {for (final i in worn) clothes[i].id},
              part: part,
              onPart: (to) => setState(() => part = to),
              onOpen: (c) => opened.add(c.name),
            ),
          ),
        ),
        scale: scale,
        look: look,
      );
    }

    setUp(() => part = null);

    testWidgets('je Art eine Überschrift, drei nebeneinander, ein Tipp öffnet', (tester) async {
      final semantics = tester.ensureSemantics();
      final clothes = await closet(tester);
      await open(tester, clothes);
      // die Art steht im Filter und als Überschrift
      for (final part in [ClothPart.top, ClothPart.bottom, ClothPart.jacket, ClothPart.extra]) {
        expect(find.text(partHeadings[part]!), findsNWidgets(2));
      }
      expect(find.text('Schuhe'), findsNothing);
      final row = [
        for (final name in ['Weißes T-Shirt', 'Oxfordhemd', 'Streifenshirt']) tester.getRect(tile(name)),
      ];
      expect({for (final r in row) r.top}, hasLength(1));
      expect({for (final r in row) r.width.round()}, {104});
      expect((row.first.left, row.last.right.round()), (16, 344));
      expect(tester.getRect(find.widgetWithText(ChoiceChip, 'Alle')).left, 16);
      // die Filterzeile rollt bis an den Rand, nicht nur bis zum Inhalt
      expect(tester.getSize(find.byType(SingleChildScrollView)).width, 360);
      expect(tester.getRect(tile('Langes graues Hemd aus Leinen')).left, row.first.left);
      await tester.tap(tile('Oxfordhemd'));
      expect(opened, ['Oxfordhemd']);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      semantics.dispose();
    });

    testWidgets('der Filter zeigt eine Art ohne Überschrift, „Alle“ holt den Rest zurück', (tester) async {
      final semantics = tester.ensureSemantics();
      final clothes = await closet(tester);
      await open(tester, clothes);
      await tester.tap(find.widgetWithText(ChoiceChip, 'Hosen und Röcke'));
      await settle(tester);
      expect(part, ClothPart.bottom);
      expect(tile('Blaue Jeans'), findsOneWidget);
      expect(tile('Oxfordhemd'), findsNothing);
      expect(find.text('Hosen und Röcke'), findsOneWidget);
      await tester.tap(find.widgetWithText(ChoiceChip, 'Alle'));
      await settle(tester);
      expect(tile('Oxfordhemd'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('gibt es zur gewählten Art nichts mehr, steht alles da', (tester) async {
      final clothes = await closet(tester);
      part = ClothPart.shoes;
      await open(tester, clothes);
      expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Alle')).selected, isTrue);
      expect(find.text('Oxfordhemd'), findsOneWidget);
    });

    testWidgets('schmutzig ist blass mit Symbol, heute an geht davor', (tester) async {
      final semantics = tester.ensureSemantics();
      final clothes = await closet(tester);
      await open(tester, clothes, dirty: {1, 2}, worn: {1});
      expect(tile('Oxfordhemd, heute an'), findsOneWidget);
      expect(tile('Streifenshirt, im Wäschekorb'), findsOneWidget);
      final mark = find.byIcon(Icons.local_laundry_service_rounded);
      expect(mark, findsOneWidget);
      expect(tester.getRect(tile('Streifenshirt, im Wäschekorb')).contains(tester.getCenter(mark)), isTrue);
      expect(
        [
          for (final name in ['Weißes T-Shirt', 'Oxfordhemd, heute an', 'Streifenshirt, im Wäschekorb'])
            tester.widget<Opacity>(find.descendant(of: tile(name), matching: find.byType(Opacity))).opacity,
        ],
        [1, 1, 0.42],
      );
      semantics.dispose();
    });

    testWidgets('ohne Foto das Symbol, sonst das Foto und nach dem Freistellen der Ausschnitt', (tester) async {
      final clothes = await closet(tester);
      await open(tester, clothes);
      expect(find.descendant(of: find.byType(ClothPicture), matching: find.byType(Symbol)), findsNWidgets(3));
      List<String> shown() => [
        for (final i in tester.widgetList<Image>(
          find.descendant(of: find.byType(ClothPicture), matching: find.byType(Image)),
        ))
          switch (i.image) {
            FileImage(:final file) => file.path,
            ResizeImage(:final imageProvider) => (imageProvider as FileImage).file.path,
            _ => '',
          },
      ];
      expect(shown(), everyElement(endsWith('.jpg')));
      await tester.runAsync(() => cuts.offer([for (final c in clothes) ?c.photo]));
      await settle(tester);
      expect(shown(), everyElement(endsWith('-lay-s.png')));
    });

    testWidgets('ab 160 % eine Spalte, Bild links, Name rechts', (tester) async {
      final semantics = tester.ensureSemantics();
      final clothes = await closet(tester);
      await open(tester, clothes, scale: 2, dirty: {0});
      final first = tester.getRect(tile('Weißes T-Shirt, im Wäschekorb'));
      expect(first.width, 328);
      expect(tester.getRect(tile('Oxfordhemd')).top, greaterThan(first.bottom));
      expect(
        tester.getRect(find.byType(ClothPicture).first).right,
        lessThan(tester.getRect(find.text('Weißes T-Shirt')).left),
      );
      expect(tester.takeException(), isNull);
      semantics.dispose();
    });

    testWidgets('bei 130 % stehen zwei nebeneinander, lange Wörter bleiben in einer Zeile', (tester) async {
      final jackets = (await tester.runAsync(
        () async => [await add('Übergangsjacke', ClothPart.jacket), await add('Kapuzenpullover', ClothPart.jacket)],
      ))!;
      for (final (scale, width) in [(1.0, 104), (1.3, 160)]) {
        await open(tester, jackets, scale: scale);
        for (final jacket in jackets) {
          expect(tester.getSize(tile(jacket.name)).width.round(), width);
          expect(tester.getSize(find.text(jacket.name)).height, lessThan(13 * scale * 1.5), reason: jacket.name);
        }
      }
    });

    testWidgets('Bilder und Kontrast: hell, dunkel, 130 und 200 %', (tester) async {
      final semantics = tester.ensureSemantics();
      final clothes = await closet(tester);
      await tester.runAsync(() => cuts.offer([for (final c in clothes) ?c.photo]));
      for (final (look, scale) in [
        (Brightness.light, 1.0),
        (Brightness.dark, 1.0),
        (Brightness.light, 1.3),
        (Brightness.light, 2.0),
      ]) {
        await open(tester, clothes, look: look, scale: scale, dirty: {2});
        await until(
          tester,
          () => tester.widgetList<RawImage>(find.byType(RawImage)).every((shot) => shot.image != null),
          'Bilder geladen',
        );
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        await takePicture(tester, 'sachen_${look.name}_${(scale * 100).round()}');
      }
      semantics.dispose();
    });
  });

  group('Blatt', () {
    ClothStep? step;

    Future<void> open(
      WidgetTester tester,
      ClothRow cloth, {
      bool wornToday = false,
      bool dirty = false,
      DateTime? lastWorn,
      double scale = 1,
      Brightness look = Brightness.light,
      double height = 780,
    }) async {
      step = null;
      await pump(
        tester,
        (context) => TextButton(
          onPressed: () async => step = await showCloth(
            context,
            cloth: cloth,
            cuts: cuts,
            wornToday: wornToday,
            dirty: dirty,
            lastWorn: lastWorn,
          ),
          child: const Text('auf'),
        ),
        scale: scale,
        look: look,
        height: height,
      );
      await tester.tap(find.text('auf'));
      await until(tester, () => find.text('Ändern').evaluate().isNotEmpty, 'Blatt offen');
    }

    testWidgets('der schwarze Knopf richtet sich nach heute, dann nach der Wäsche', (tester) async {
      final shirt = (await tester.runAsync(() => add('Oxfordhemd', ClothPart.top, color: 'Blau')))!;
      for (final (wornToday, dirty, word, told) in [
        (false, false, 'Habe ich an', ClothStep.wear),
        (true, false, 'Doch nicht an', ClothStep.takeOff),
        (true, true, 'Doch nicht an', ClothStep.takeOff),
        (false, true, 'Gewaschen', ClothStep.washed),
      ]) {
        await open(tester, shirt, wornToday: wornToday, dirty: dirty);
        expect(find.byType(FilledButton), findsOneWidget);
        expect(find.text('In die Wäsche'), dirty ? findsNothing : findsOneWidget);
        await tester.tap(find.widgetWithText(FilledButton, word));
        await settle(tester);
        expect(step, told);
      }
    });

    testWidgets('jeder Knopf schließt das Blatt und sagt nur, was gewählt wurde', (tester) async {
      final shirt = (await tester.runAsync(() => add('Oxfordhemd', ClothPart.top, shot: true)))!;
      for (final (word, told) in [
        ('In die Wäsche', ClothStep.basket),
        ('Ändern', ClothStep.change),
        ('Kombinieren', ClothStep.combine),
        ('Neues Foto', ClothStep.photo),
      ]) {
        await open(tester, shirt);
        await tester.tap(find.text(word));
        await settle(tester);
        expect((step, find.text(word).evaluate().length), (told, 0));
      }
      expect((await tester.runAsync(db.clothEvents))!, isEmpty);
    });

    testWidgets('Art, Farbe, Wärme, zuletzt getragen und Wäschekorb', (tester) async {
      final shirt = (await tester.runAsync(() => add('Oxfordhemd', ClothPart.top, color: 'Blau')))!;
      final today = DateTime.parse((await tester.runAsync(db.today))!);
      await open(tester, shirt, lastWorn: today.subtract(const Duration(days: 5)), dirty: true);
      expect(find.text('Oberteil, Blau, Mittel. Im Wäschekorb. Zuletzt vor 5 Tagen.'), findsOneWidget);
      expect(find.text('Foto machen'), findsOneWidget);
      await open(tester, shirt, wornToday: true, dirty: true, lastWorn: today);
      expect(find.text('Oberteil, Blau, Mittel. Heute getragen.'), findsOneWidget);
    });

    testWidgets('der Satz zum Ausschnitt: noch dabei, fertig, nicht gegangen, nichts erkannt', (tester) async {
      final shirt = (await tester.runAsync(() => add('Oxfordhemd', ClothPart.top, shot: true)))!;
      held = Completer<void>();
      cuts.offer([shirt.photo!]).ignore();
      await until(tester, () => asked == 1, 'angefangen');
      await open(tester, shirt);
      expect(find.text('Das Foto wird noch freigestellt.'), findsOneWidget);
      held!.complete();
      await until(tester, () => cuts.of(shirt.photo) != null, 'fertig');
      expect(find.textContaining('freigestellt'), findsNothing);

      final other = (await tester.runAsync(() => add('Jeans', ClothPart.bottom, shot: true)))!;
      await open(tester, other);
      expect(find.text('Noch nicht freigestellt.'), findsOneWidget);
      nothing = true;
      held = null;
      await tester.runAsync(() => cuts.offer([other.photo!]));
      await settle(tester);
      expect(find.text(wholeText), findsOneWidget);
    });

    testWidgets('Bilder: hell, dunkel und bei 200 % rollt es', (tester) async {
      final semantics = tester.ensureSemantics();
      final shirt = (await tester.runAsync(() => add('Oxfordhemd', ClothPart.top, shot: true, color: 'Blau')))!;
      await tester.runAsync(() => cuts.offer([shirt.photo!]));
      for (final (look, scale) in [(Brightness.light, 1.0), (Brightness.dark, 1.0), (Brightness.light, 2.0)]) {
        await open(tester, shirt, look: look, scale: scale);
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await takePicture(tester, 'blatt_${look.name}_${(scale * 100).round()}');
        await tester.ensureVisible(find.text('Neues Foto'));
        await settle(tester);
        if (scale == 2) await takePicture(tester, 'blatt_200_unten');
        await tester.tap(find.text('Neues Foto'));
        await settle(tester);
        expect(step, ClothStep.photo);
      }
      semantics.dispose();
    });
  });

  group('Formular', () {
    Change? change;

    Future<void> open(
      WidgetTester tester,
      ClothRow cloth, {
      double scale = 1,
      Brightness look = Brightness.light,
    }) async {
      change = null;
      await pump(
        tester,
        (context) => TextButton(
          onPressed: () async => change = await Navigator.push<Change>(
            context,
            MaterialPageRoute(
              builder: (_) => ClothEditor(
                db: db,
                kit: PhotoKit(waker: FakeWaker(), lens: PhotoLens.new),
                cloth: cloth,
                cuts: cuts,
              ),
            ),
          ),
          child: const Text('auf'),
        ),
        scale: scale,
        look: look,
      );
      await tester.tap(find.text('auf'));
      await settle(tester);
    }

    Future<ClothRow> draft(WidgetTester tester) async => draftCloth(
      'Hemd',
      ClothPart.top,
      photo: (await tester.runAsync(() => PhotoFiles(dir).save(clothPhotos, photo)))!,
      today: '2026-12-24',
    );

    Future<void> save(WidgetTester tester) async {
      await tester.tap(find.text('Speichern'));
      await until(tester, () => change != null, 'gespeichert');
    }

    File big(String photo) => File('${dir.path}/${layPath(photo)}');
    List<FileSystemEntity> files() => Directory('${dir.path}/$clothPhotos').listSync();

    testWidgets('eine neue Sache wird schon vor dem Speichern freigestellt', (tester) async {
      final shirt = await draft(tester);
      await open(tester, shirt);
      await until(tester, () => cuts.of(shirt.photo) != null, 'freigestellt');
      expect(find.text('So sieht sie im Schrank aus'), findsOneWidget);
      expect(find.byType(ClothPicture), findsOneWidget);
      await save(tester);
      expect(big(shirt.photo!).lengthSync(), greaterThan(0));
    });

    testWidgets('verworfen, während es noch läuft: weder Foto noch Ausschnitt bleiben', (tester) async {
      held = Completer<void>();
      final shirt = await draft(tester);
      await open(tester, shirt);
      await until(tester, () => asked == 1, 'angefangen');
      expect(find.text('Das Foto wird noch freigestellt.'), findsOneWidget);
      Navigator.pop(tester.element(find.byType(ClothEditor)));
      await settle(tester);
      held!.complete();
      await until(tester, () => !cuts.running, 'fertig');
      expect(files(), isEmpty);
    });

    testWidgets('„Ganzes Foto“ während des Freistellens gilt nach dem Speichern', (tester) async {
      held = Completer<void>();
      final shirt = await draft(tester);
      await open(tester, shirt);
      await until(tester, () => asked == 1, 'angefangen');
      await tester.tap(find.text('Ganzes Foto nehmen'));
      await settle(tester);
      expect(find.text(wholeText), findsOneWidget);
      expect(big(shirt.photo!).existsSync(), isFalse);
      await save(tester);
      held!.complete();
      await until(tester, () => cuts.whole(shirt.photo!), 'ganzes Foto');
      expect((big(shirt.photo!).lengthSync(), files().length), (0, 2));
    });

    testWidgets('gewählt, aber nicht gespeichert: der Ausschnitt bleibt', (tester) async {
      final shirt = (await tester.runAsync(() => add('Hemd', ClothPart.top, shot: true)))!;
      await tester.runAsync(() => cuts.offer([shirt.photo!]));
      await open(tester, shirt);
      await tester.tap(find.text('Ganzes Foto nehmen'));
      await settle(tester);
      expect(find.byType(ClothPicture), findsNothing);
      Navigator.pop(tester.element(find.byType(ClothEditor)));
      await settle(tester);
      expect((cuts.of(shirt.photo) != null, big(shirt.photo!).lengthSync()), (true, drawnPng.length));
    });

    testWidgets('„Doch freistellen“ nimmt die Wahl zurück, auch nach dem Speichern', (tester) async {
      final shirt = (await tester.runAsync(() => add('Hemd', ClothPart.top, shot: true)))!;
      await tester.runAsync(() => cuts.offer([shirt.photo!]));
      await open(tester, shirt);
      await tester.tap(find.text('Ganzes Foto nehmen'));
      await tester.pump();
      await tester.tap(find.text('Doch freistellen'));
      await tester.pump();
      expect(find.byType(ClothPicture), findsOneWidget);
      await tester.tap(find.text('Ganzes Foto nehmen'));
      await save(tester);
      await until(tester, () => cuts.whole(shirt.photo!), 'ganzes Foto');
      await open(tester, shirt);
      await tester.tap(find.text('Doch freistellen'));
      await tester.pump();
      expect(find.text('Nach dem Speichern stellt Kriegich es noch mal frei.'), findsOneWidget);
      await save(tester);
      await tester.runAsync(() => cuts.offer([shirt.photo!]));
      await until(tester, () => cuts.of(shirt.photo) != null, 'wieder freigestellt');
      expect(asked, 2);
    });

    testWidgets('nur die Wahl fürs Foto geändert: Rückgängig nimmt sie zurück', (tester) async {
      final shirt = (await tester.runAsync(() => add('Hemd', ClothPart.top, shot: true)))!;
      await tester.runAsync(() => cuts.offer([shirt.photo!]));
      for (final word in ['Ganzes Foto nehmen', 'Doch freistellen']) {
        final whole = cuts.whole(shirt.photo!);
        await open(tester, shirt);
        await tester.tap(find.text(word));
        await save(tester);
        await tester.runAsync(() => cuts.offer([shirt.photo!]));
        await until(tester, () => cuts.whole(shirt.photo!) != whole, 'gewechselt');
        change!.undo().ignore();
        await until(tester, () => whole ? cuts.whole(shirt.photo!) : cuts.of(shirt.photo) != null, 'zurück');
        await until(tester, () => !cuts.running, 'fertig');
        await tester.runAsync(() => cuts.takeWhole(shirt.photo!));
      }
    });

    testWidgets('Bilder: hell, dunkel, 200 %', (tester) async {
      final shirt = (await tester.runAsync(() => add('Hemd', ClothPart.top, shot: true)))!;
      await tester.runAsync(() => cuts.offer([shirt.photo!]));
      for (final (look, scale) in [(Brightness.light, 1.0), (Brightness.dark, 1.0), (Brightness.light, 2.0)]) {
        await open(tester, shirt, look: look, scale: scale);
        expect(tester.takeException(), isNull);
        await takePicture(tester, 'formular_${look.name}_${(scale * 100).round()}');
      }
    });
  });
}
