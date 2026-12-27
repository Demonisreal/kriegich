import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/features/shell/section_page.dart';
import 'package:schritt/features/wardrobe/outfit_picture.dart';
import 'package:schritt/src/rust/api/wardrobe.dart';
import 'package:schritt/symbols.dart';
import 'package:schritt/theme.dart';

import 'pictures.dart';

const names = {
  ClothPart.top: 'Hemd',
  ClothPart.layer: 'Pullover',
  ClothPart.bottom: 'Jeans',
  ClothPart.whole: 'Kleid',
  ClothPart.jacket: 'Regenjacke',
  ClothPart.shoes: 'Sneaker',
  ClothPart.extra: 'Mütze',
};

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('schritt_outfit_'));
  tearDown(() => dir.deleteSync(recursive: true));

  // bare lässt rundherum einen durchsichtigen Rand, wie nach dem Freistellen
  Future<File> paint(WidgetTester tester, String name, int w, int h, Color color, {bool bare = false}) async {
    final file = File('${dir.path}/$name.png');
    await tester.runAsync(() async {
      final drawn = ui.PictureRecorder();
      final all = Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble());
      Canvas(drawn).drawRect(bare ? all.deflate(6) : all, Paint()..color = color);
      final image = await drawn.endRecording().toImage(w, h);
      file.writeAsBytesSync((await image.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List());
    });
    return file;
  }

  PicturePiece piece(ClothPart part, {String? id, File? photo, File? cut}) =>
      PicturePiece(id: id ?? part.name, name: names[part]!, part: part, photo: photo, cut: cut);

  Future<void> show(
    WidgetTester tester,
    List<PicturePiece> pieces, {
    void Function(String id)? onTap,
    Brightness look = Brightness.light,
    double scale = 1,
  }) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      MaterialApp(
        // sonst blendet der Wechsel auf dunkel noch über
        key: UniqueKey(),
        theme: buildTheme(look),
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: Scaffold(
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Panel(
                padding: const EdgeInsets.all(16),
                child: OutfitPicture(pieces: pieces, onTap: onTap),
              ),
            ],
          ),
        ),
      ),
    );
    // erst scheitert der Ausschnitt, dann lädt das Foto
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
  }

  Rect spot(WidgetTester tester, ClothPart part) => tester.getRect(
    find.descendant(of: find.byKey(ValueKey(part.name)), matching: find.byType(GestureDetector)).first,
  );

  testWidgets('ausgelegt: Pullover neben dem Hemd und leicht darunter, Hose darunter, Schuhe unten', (tester) async {
    final photo = await paint(tester, 'foto', 60, 80, Colors.teal);
    final wide = await paint(tester, 'schuhe', 80, 60, Colors.brown);
    await show(tester, [
      for (final part in [ClothPart.top, ClothPart.layer, ClothPart.bottom, ClothPart.shoes])
        piece(part, photo: part == ClothPart.shoes ? wide : photo),
    ], onTap: (_) {});
    final [top, layer, bottom, shoes] = [
      for (final part in [ClothPart.top, ClothPart.layer, ClothPart.bottom, ClothPart.shoes]) spot(tester, part),
    ];
    expect(layer.center.dx, greaterThan(top.right));
    expect(top.right - layer.left, inInclusiveRange(1, layer.width / 4));
    expect(bottom.center.dy, greaterThan(top.bottom));
    expect(shoes.center.dy, greaterThan(bottom.center.dy));
    for (final portrait in [top, layer, bottom]) {
      expect(portrait.width / portrait.height, closeTo(3 / 4, 0.01));
    }
    expect(shoes.width / shoes.height, closeTo(4 / 3, 0.01));
  });

  testWidgets('ein Tipp nennt die Sache, wo zwei übereinanderliegen die obere', (tester) async {
    final photo = await paint(tester, 'foto', 60, 80, Colors.teal);
    final tapped = <String>[];
    await show(tester, [
      for (final part in [ClothPart.top, ClothPart.layer, ClothPart.shoes]) piece(part, photo: photo),
    ], onTap: tapped.add);
    final both = spot(tester, ClothPart.top).intersect(spot(tester, ClothPart.layer));
    await tester.tapAt(both.center);
    await tester.tapAt(spot(tester, ClothPart.layer).center);
    await tester.tapAt(spot(tester, ClothPart.shoes).center);
    expect(tapped, ['top', 'layer', 'shoes']);
  });

  testWidgets('leerer Ausschnitt zeigt das Foto, kaputtes oder fehlendes Foto das Symbol', (tester) async {
    final photo = await paint(tester, 'foto', 60, 80, Colors.teal);
    final empty = File('${dir.path}/leer-cut.png')..createSync();
    final broken = File('${dir.path}/kaputt.jpg')..writeAsStringSync('kein Bild');
    await show(tester, [
      piece(ClothPart.top, photo: photo, cut: empty),
      piece(ClothPart.bottom, photo: broken, cut: empty),
      piece(ClothPart.shoes, photo: File('${dir.path}/weg.jpg')),
      piece(ClothPart.extra),
    ]);
    expect(tester.takeException(), isNull);
    Finder inside(ClothPart part, Finder what) => find.descendant(of: find.byKey(ValueKey(part.name)), matching: what);
    expect(inside(ClothPart.top, find.byType(RawImage)), findsOneWidget);
    expect(inside(ClothPart.top, find.byType(Symbol)), findsNothing);
    for (final part in [ClothPart.bottom, ClothPart.shoes, ClothPart.extra]) {
      expect(inside(part, find.byType(Symbol)), findsOneWidget, reason: part.name);
    }
  });

  testWidgets('große Fotos werden in Anzeigegröße geladen', (tester) async {
    final photo = await paint(tester, 'gross', 1200, 1600, Colors.teal);
    await show(tester, [piece(ClothPart.top, photo: photo), piece(ClothPart.bottom, photo: photo)]);
    for (final shown in tester.widgetList<RawImage>(find.byType(RawImage))) {
      expect(shown.image!.width, lessThan(200));
    }
  });

  testWidgets('TalkBack hört einen Satz mit allen Namen und sonst nichts', (tester) async {
    final semantics = tester.ensureSemantics();
    await show(tester, [
      for (final part in [ClothPart.top, ClothPart.bottom, ClothPart.shoes]) piece(part),
    ], onTap: (_) {});
    final heard = tester.getSemantics(find.bySemanticsLabel('Outfit: Hemd, Jeans und Sneaker.'));
    expect(heard.childrenCount, 0);
    await show(tester, [piece(ClothPart.whole)]);
    expect(find.bySemanticsLabel('Outfit: Kleid.'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('ein bis sieben Teile, hell, dunkel und bei 200 %: alles bleibt im Bild', (tester) async {
    final white = await paint(tester, 'weiss', 90, 100, Colors.white, bare: true);
    final black = await paint(tester, 'schwarz', 50, 120, const Color(0xFF17171A), bare: true);
    final photo = await paint(tester, 'foto', 60, 80, Colors.teal);
    for (final parts in <List<ClothPart>>[
      [.top],
      [.extra],
      [.top, .bottom],
      [.whole, .shoes],
      [.layer, .bottom, .shoes],
      [.bottom, .shoes, .extra],
      [.whole, .jacket, .shoes, .extra],
      [.top, .layer, .bottom, .shoes, .extra],
      [.top, .layer, .bottom, .jacket, .shoes, .extra],
      [.top, .layer, .bottom, .jacket, .shoes, .extra, .extra],
      [.top, .top, .bottom, .bottom],
    ]) {
      for (final (look, scale) in [(Brightness.light, 1.0), (Brightness.dark, 1.0), (Brightness.light, 2.0)]) {
        final reason = '${parts.map((p) => p.name).join('-')} ${look.name} $scale';
        await show(
          tester,
          [
            for (final (i, part) in parts.indexed)
              piece(
                part,
                id: '$i',
                cut: switch (part) {
                  .top || .whole => white,
                  .bottom => black,
                  _ => null,
                },
                photo: i.isOdd ? photo : null,
              ),
          ],
          look: look,
          scale: scale,
        );
        expect(tester.takeException(), isNull, reason: reason);
        final frame = tester.getRect(find.byType(OutfitPicture)).inflate(0.5);
        expect(frame.height, lessThan(410), reason: reason);
        for (var i = 0; i < parts.length; i++) {
          final place = tester.getRect(find.byKey(ValueKey('$i')));
          expect(frame.expandToInclude(place), frame, reason: reason);
          expect(place.shortestSide, greaterThanOrEqualTo(48), reason: reason);
        }
        await takePicture(tester, 'outfit_${reason.replaceAll(' ', '_')}');
      }
    }
    await show(tester, []);
    expect(tester.getSize(find.byType(OutfitPicture)).height, 0);
  });
}
