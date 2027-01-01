import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart' show ClothRow;
import 'package:schritt/data/photo_files.dart' show clothPhotos;
import 'package:schritt/features/wardrobe/cut_outs.dart';
import 'package:schritt/features/wardrobe/outfit_picture.dart';
import 'package:schritt/src/rust/api/wardrobe.dart';
import 'package:schritt/symbols.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';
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

typedef _Case = (String, List<(ClothPart, double)>, List<(int, List<double>, List<double>)>);

// Plätze aus dem freigegebenen Entwurf: welches Teil, sein Rechteck, was davon zu sehen ist; hinten zuerst
const cases = <_Case>[
  (
    'nur Oberteil, kurze Hose',
    [(ClothPart.top, 100 / 88), (ClothPart.bottom, 74 / 66), (ClothPart.shoes, 112 / 50)],
    [
      (1, [26, 59.4, 62, 91.5], [26, 59.4, 62, 91.5]),
      (2, [26, 111.5, 62, 127.6], [26, 111.5, 62, 127.6]),
      (0, [19, 18.4, 69, 62.4], [19, 18.4, 69, 62.4]),
    ],
  ),
  (
    'Pullover über Shirt',
    [(ClothPart.layer, 104 / 98), (ClothPart.top, 100 / 88), (ClothPart.bottom, 66 / 156), (ClothPart.shoes, 112 / 48)],
    [
      (2, [26, 45, 62, 130.1], [26, 45, 62, 130.1]),
      (3, [25.3, 127, 62.7, 143], [25.3, 127, 62.7, 143]),
      (1, [19, 6, 69, 50], [44, 6, 69, 50]),
      (0, [19.6, 3, 68.4, 49], [19.6, 3, 44, 49]),
    ],
  ),
  (
    'Kleid',
    [(ClothPart.whole, 88 / 150), (ClothPart.shoes, 112 / 50)],
    [
      (1, [26, 114, 62, 130], [26, 114, 62, 130]),
      (0, [21.1, 16, 66.9, 94], [21.1, 16, 66.9, 94]),
    ],
  ),
  (
    'Jacke, Kleid, Mütze',
    [
      (ClothPart.jacket, 104 / 108),
      (ClothPart.whole, 88 / 150),
      (ClothPart.shoes, 92 / 74),
      (ClothPart.extra, 70 / 58),
    ],
    [
      (2, [21.1, 111.5, 50.9, 135.5], [21.1, 111.5, 50.9, 135.5]),
      (1, [13.1, 13.5, 58.9, 91.5], [36, 13.5, 58.9, 91.5]),
      (0, [12.9, 10.5, 59.1, 58.5], [12.9, 10.5, 36, 58.5]),
      (3, [63, 68.5, 87, 88.4], [63, 68.5, 87, 88.4]),
    ],
  ),
  (
    'kalt, sieben Teile',
    [
      (ClothPart.jacket, 100 / 168),
      (ClothPart.layer, 106 / 106),
      (ClothPart.top, 104 / 98),
      (ClothPart.bottom, 66 / 156),
      (ClothPart.shoes, 92 / 74),
      (ClothPart.extra, 70 / 58),
      (ClothPart.extra, 52 / 78),
    ],
    [
      (3, [18, 45, 54, 130.1], [18, 45, 54, 130.1]),
      (4, [21.1, 119, 50.9, 143], [21.1, 119, 50.9, 143]),
      (2, [12.7, 12, 59.3, 56], [36, 51, 50, 56]),
      (1, [13, 5, 59, 51], [36, 5, 59, 51]),
      (0, [13, 3, 59, 80.3], [13, 3, 36, 80.3]),
      (5, [63, 61, 87, 80.9], [63, 61, 87, 80.9]),
      (6, [66.3, 91, 83.7, 117], [66.3, 91, 83.7, 117]),
    ],
  ),
  (
    'Regenjacke über Hemd',
    [
      (ClothPart.jacket, 104 / 108),
      (ClothPart.top, 96 / 100),
      (ClothPart.bottom, 66 / 156),
      (ClothPart.shoes, 112 / 48),
    ],
    [
      (2, [26, 45, 62, 130.1], [26, 45, 62, 130.1]),
      (3, [25.3, 127, 62.7, 143], [25.3, 127, 62.7, 143]),
      (1, [22.9, 6, 65.1, 50], [44, 6, 65.1, 50]),
      (0, [20.9, 3, 67.1, 51], [20.9, 3, 44, 51]),
    ],
  ),
  (
    'ohne Hose',
    [(ClothPart.top, 96 / 100), (ClothPart.shoes, 112 / 48)],
    [
      (1, [25.3, 97, 62.7, 113], [25.3, 97, 62.7, 113]),
      (0, [22.9, 33, 65.1, 77], [22.9, 33, 65.1, 77]),
    ],
  ),
  (
    'ohne Oberteil und Schuhe',
    [(ClothPart.layer, 104 / 108), (ClothPart.bottom, 66 / 156)],
    [
      (1, [26, 51, 62, 136], [26, 51, 62, 136]),
      (0, [21.9, 10, 66.1, 56], [21.9, 10, 66.1, 56]),
    ],
  ),
  (
    'Pullover über Kleid',
    [(ClothPart.layer, 104 / 98), (ClothPart.whole, 88 / 150), (ClothPart.shoes, 112 / 50)],
    [
      (2, [26, 115.5, 62, 131.5], [26, 115.5, 62, 131.5]),
      (1, [21.1, 17.5, 66.9, 95.5], [44, 17.5, 66.9, 95.5]),
      (0, [19.6, 14.5, 68.4, 60.5], [19.6, 14.5, 44, 60.5]),
    ],
  ),
  (
    'Jacke, Pullover, Kleid',
    [
      (ClothPart.jacket, 104 / 108),
      (ClothPart.layer, 104 / 98),
      (ClothPart.whole, 88 / 150),
      (ClothPart.shoes, 92 / 74),
    ],
    [
      (3, [29.1, 111.5, 58.9, 135.5], [29.1, 111.5, 58.9, 135.5]),
      (2, [21.1, 13.5, 66.9, 91.5], [44, 13.5, 66.9, 91.5]),
      (1, [19.6, 12.5, 68.4, 58.5], [44, 12.5, 68.4, 58.5]),
      (0, [20.9, 10.5, 67.1, 58.5], [20.9, 10.5, 44, 58.5]),
    ],
  ),
];

const colors = ['Weiß', 'Schwarz', 'Blau', 'Bunt', null];

ClothRow cloth(ClothPart part, {String? id, String? photo, String? color}) => ClothRow(
  id: id ?? part.name,
  name: names[part]!,
  part: part,
  warmth: 2,
  wears: 1,
  rain: false,
  occasions: 3,
  many: false,
  delicate: false,
  color: color,
  photo: photo,
  addedDay: '2026-12-24',
  updatedAt: DateTime(2026, 12, 24),
);

void main() {
  late Directory dir;

  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);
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

  group('Figur', () {
    List<double> sides(Rect r) => [r.left, r.top, r.right, r.bottom];

    for (final (name, pieces, spots) in cases) {
      test(name, () {
        final laid = layFigure([for (final (part, ratio) in pieces) (part: part, ratio: ratio)]);
        expect([for (final l in laid) l.at], [for (final (at, _, _) in spots) at]);
        for (final (i, (_, box, shown)) in spots.indexed) {
          expect(sides(laid[i].box), [for (final x in box) closeTo(x, 0.06)], reason: 'Platz ${laid[i].at}');
          expect(sides(laid[i].shown), [for (final x in shown) closeTo(x, 0.06)], reason: 'zu sehen ${laid[i].at}');
        }
      });
    }

    test('zwischen zwei Hälften bleibt ein Spalt, nichts ragt aus dem Rahmen', () {
      final parts = ClothPart.values;
      for (final ratio in [0.2, 0.7, 1.0, 1.6, 4.0]) {
        for (var mask = 1; mask < 1 << parts.length; mask++) {
          final laid = layFigure([
            for (final (i, part) in parts.indexed)
              if (mask & 1 << i != 0) (part: part, ratio: ratio),
          ], seam: 1);
          for (final l in laid) {
            expect(
              (Offset.zero & figureSize).inflate(0.01).expandToInclude(l.box),
              (Offset.zero & figureSize).inflate(0.01),
            );
            expect(l.shown.isEmpty, isFalse);
          }
        }
      }
      final [under, over] = layFigure([(part: .layer, ratio: 1), (part: .top, ratio: 1)], seam: 1);
      expect(under.shown.left - over.shown.right, closeTo(1, 0.001));
    });

    test('leer, doppelt oder drei Mützen: höchstens ein Teil je Art und zwei Stück Zubehör', () {
      expect(layFigure([]), isEmpty);
      final laid = layFigure([
        for (final part in <ClothPart>[.top, .top, .extra, .extra, .extra]) (part: part, ratio: 1),
      ]);
      expect([for (final l in laid) l.at], [0, 2, 3]);
    });

    Future<CutOuts> closet(WidgetTester tester, {bool cut = false}) async {
      final folder = Directory('${dir.path}/$clothPhotos')..createSync(recursive: true);
      if (cut) {
        final shirt = await paint(tester, 'hemd', 60, 66, Colors.teal);
        shirt.copySync('${folder.path}/hemd-lay.png');
        shirt.copySync('${folder.path}/hemd-lay-s.png');
      }
      final db = (await tester.runAsync(() => bareDb(dir: dir)))!;
      addTearDown(() => tester.runAsync(db.close));
      final cuts = CutOuts(db);
      // liest einmal, was da ist
      await tester.runAsync(() => cuts.offer(const []));
      return cuts;
    }

    Future<void> showAll(WidgetTester tester, List<Widget> children, {Brightness look = Brightness.light}) async {
      tester.view.physicalSize = const Size(360, 1500);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          theme: buildTheme(look),
          builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
          home: Builder(
            builder: (context) => ColoredBox(
              color: Palette.of(context).chip,
              child: Wrap(spacing: 20, runSpacing: 20, children: children),
            ),
          ),
        ),
      );
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump();
      }
    }

    testWidgets('der Ausschnitt kommt in die Figur, ohne einen steht eine Form da', (tester) async {
      final cuts = await closet(tester, cut: true);
      final worn = [
        cloth(.top, photo: '$clothPhotos/hemd.jpg'),
        cloth(.bottom, photo: '$clothPhotos/weg.jpg', color: 'Blau'),
        cloth(.shoes),
      ];
      final semantics = tester.ensureSemantics();
      await showAll(tester, [
        OutfitFigure(clothes: worn, cuts: cuts, width: 88),
        OutfitFigure(clothes: worn, cuts: cuts, width: 176),
      ]);
      expect(tester.takeException(), isNull);
      final files = [
        for (final image in tester.widgetList<Image>(find.byType(Image)))
          (image.image as FileImage).file.path.split('/').last,
      ];
      expect(files, ['hemd-lay-s.png', 'hemd-lay.png']);
      expect(tester.getSize(find.byType(OutfitFigure).first), const Size(88, 146));
      expect(tester.getSize(find.byType(Image).first).width, closeTo(40, 0.01));
      expect(find.bySemanticsLabel(RegExp('.')), findsNothing);
      semantics.dispose();
    });

    testWidgets('gezeichnete Formen in allen Farben, hell und dunkel', (tester) async {
      final cuts = await closet(tester);
      for (final look in Brightness.values) {
        await showAll(tester, [
          for (final (i, (_, pieces, _)) in cases.indexed)
            OutfitFigure(
              clothes: [
                for (final (k, (part, _)) in pieces.indexed)
                  cloth(part, id: '$i-$k', color: colors[(i + k) % colors.length]),
              ],
              cuts: cuts,
              width: 100,
            ),
        ], look: look);
        expect(tester.takeException(), isNull);
        await takePicture(tester, 'formen_${look.name}');
      }
    });

    testWidgets('Weiß neben Weiß bekommt eine Linie, andere Farben nicht', (tester) async {
      final cuts = await closet(tester);
      final line = find.descendant(
        of: find.byType(OutfitFigure),
        matching: find.byWidgetPredicate((w) => w is ColoredBox && w.color == const Color(0xFF7B7B84)),
      );
      for (final (over, under, lines) in [('Weiß', 'Weiß', 1), ('Weiß', 'Blau', 0), ('Blau', 'Blau', 0)]) {
        await showAll(tester, [
          OutfitFigure(
            clothes: [
              cloth(.top, color: under),
              cloth(.layer, color: over),
            ],
            cuts: cuts,
            width: 176,
          ),
        ]);
        expect(line, findsNWidgets(lines), reason: '$over über $under');
      }
      expect(line, findsNothing);
    });

    testWidgets('ein Teil für sich: Ausschnitt, Foto oder Symbol', (tester) async {
      final cuts = await closet(tester, cut: true);
      (await paint(tester, 'foto', 60, 80, Colors.brown)).copySync('${dir.path}/$clothPhotos/foto.jpg');
      Widget one(String id, String? photo) => SizedBox(
        key: ValueKey(id),
        width: 84,
        height: 92,
        child: ClothPicture(
          cloth: cloth(.top, photo: photo),
          cuts: cuts,
        ),
      );
      await showAll(tester, [
        one('cut', '$clothPhotos/hemd.jpg'),
        one('foto', '$clothPhotos/foto.jpg'),
        one('weg', '$clothPhotos/weg.jpg'),
        one('ohne', null),
      ]);
      Finder inside(String id, Type type) => find.descendant(of: find.byKey(ValueKey(id)), matching: find.byType(type));
      expect(tester.widget<ClipRRect>(inside('cut', ClipRRect)).clipBehavior, Clip.none);
      expect(tester.getSize(inside('cut', RawImage)).height, closeTo(92, 0.5));
      expect(tester.getSize(inside('foto', ClipRRect)), const Size(69, 92));
      expect(inside('weg', Symbol), findsOneWidget);
      expect(inside('ohne', Symbol), findsOneWidget);
    });
  });
}
