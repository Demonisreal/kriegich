import 'dart:io';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../../data/db.dart' show ClothRow;
import '../../src/rust/api/wardrobe.dart';
import '../../symbols.dart';
import '../../theme.dart';
import 'cut_outs.dart';
import 'wardrobe.dart';

// box ist der Platz des Teils, shown der Ausschnitt davon, den nichts verdeckt
typedef Laid = ({int at, Rect box, Rect shown});

const figureSize = Size(88, 146);

const _boxes = {
  ClothPart.top: (inner: Size(40, 44), outer: Size(62, 54)),
  ClothPart.layer: (inner: Size(44, 46), outer: Size(66, 58)),
  ClothPart.jacket: (inner: Size(46, 48), outer: Size(68, 86)),
  ClothPart.whole: (inner: Size(40, 78), outer: Size(60, 112)),
  ClothPart.bottom: (inner: Size(36, 30), outer: Size(46, 92)),
  ClothPart.shoes: (inner: Size(36, 16), outer: Size(40, 24)),
  ClothPart.extra: (inner: Size(24, 0), outer: Size(24, 26)),
};

// füllt den inneren Kasten und bleibt im äußeren, so wirkt ein Hemd mit offenen Ärmeln nicht schmaler
Size _sized(ClothPart part, double ratio) {
  final (:inner, :outer) = _boxes[part]!;
  final wide = max(inner.width, inner.height * ratio);
  final fit = min(1.0, min(outer.width / wide, outer.height * ratio / wide));
  return Size(wide * fit, wide / ratio * fit);
}

// ratio ist Breite durch Höhe, seam der Spalt zwischen zwei Hälften; von hinten nach vorn sortiert
List<Laid> layFigure(List<({ClothPart part, double ratio})> pieces, {double seam = 0}) {
  int? first(ClothPart part) {
    final at = pieces.indexWhere((p) => p.part == part);
    return at < 0 ? null : at;
  }

  final extras = [
    for (final (i, p) in pieces.indexed)
      if (p.part == ClothPart.extra) i,
  ].take(2).toList();
  final middle = extras.isEmpty ? 44.0 : 36.0;

  Rect place(int at, double top, {double? x}) {
    final size = _sized(pieces[at].part, pieces[at].ratio);
    return Rect.fromLTWH((x ?? middle) - size.width / 2, top, size.width, size.height);
  }

  Laid full(int at, Rect box) => (at: at, box: box, shown: box);
  Laid leftHalf(int at, Rect box) =>
      (at: at, box: box, shown: Rect.fromLTRB(box.left, box.top, middle - seam / 2, box.bottom));
  Laid rightHalf(int at, Rect box) =>
      (at: at, box: box, shown: Rect.fromLTRB(middle + seam / 2, box.top, box.right, box.bottom));

  final legs = switch (first(ClothPart.bottom)) {
    final at? => full(at, place(at, 44)),
    null => null,
  };
  final worn = [?first(ClothPart.jacket), ?first(ClothPart.layer), ?(first(ClothPart.top) ?? first(ClothPart.whole))];
  final body = <Laid>[];
  switch (worn) {
    case [final only]:
      body.add(full(only, place(only, 3)));
    case [final over, final under]:
      body.addAll([rightHalf(under, place(under, 5)), leftHalf(over, place(over, 2))]);
    case [final jacket, final layer, final under]:
      final mid = place(layer, 4);
      if (pieces[under].part == ClothPart.whole) {
        body.add(rightHalf(under, place(under, 5)));
      } else {
        // nur sein Saum schaut unter dem Pullover hervor
        final flat = place(under, 0);
        final box = flat.shift(Offset(0, mid.bottom + 5 - flat.height));
        final peek = Rect.fromLTRB(middle + seam / 2, mid.bottom, min(middle + 14, box.right), box.bottom);
        body.add((at: under, box: box, shown: peek));
      }
      body.addAll([rightHalf(layer, mid), leftHalf(jacket, place(jacket, 2))]);
  }

  final hem = [?legs, ...body].fold(0.0, (low, l) => max(low, l.box.bottom));
  final spots = [
    ?legs,
    if (first(ClothPart.shoes) case final at?)
      full(at, place(at, hem == 0 ? 60 : min(142 - place(at, 0).height, hem + 20))),
    ...body,
    for (final (i, at) in extras.indexed) full(at, place(at, 60 + 30.0 * i, x: 75)),
  ];
  if (spots.isEmpty) return spots;
  final top = spots.map((l) => l.box.top).reduce(min);
  final low = spots.map((l) => l.box.bottom).reduce(max);
  final down = Offset(0, (figureSize.height - top - low) / 2);
  return [for (final l in spots) (at: l.at, box: l.box.shift(down), shown: l.shown.shift(down))];
}

// derselbe Ton wie der Saum in CutOut.kt
const _hem = Color(0xFF7B7B84);
const _hemmed = {'Weiß', 'Schwarz'};

// darüber reichen die 320 Pixel nicht mehr
const _smallUpTo = 160.0;

// das Outfit wie angezogen; Namen und Knopf stehen beim Aufrufer
class OutfitFigure extends StatelessWidget {
  const OutfitFigure({super.key, required this.clothes, required this.cuts, required this.width});

  final List<ClothRow> clothes;
  final CutOuts cuts;
  final double width;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: RepaintBoundary(
      child: SizedBox(
        width: width,
        height: width * figureSize.height / figureSize.width,
        child: ListenableBuilder(
          listenable: cuts,
          builder: (_, _) {
            final shots = [for (final c in clothes) cuts.of(c.photo)];
            return cuts.listed ? _figure(shots) : const SizedBox();
          },
        ),
      ),
    ),
  );

  Widget _figure(List<Cut?> shots) {
    final unit = width / figureSize.width;
    final laid = layFigure([
      for (final (i, c) in clothes.indexed) (part: c.part, ratio: shots[i]?.size.aspectRatio ?? _shapes[c.part]!.ratio),
    ], seam: 1 / unit);
    // Weiß neben Weiß sähe aus wie ein einziges, schiefes Teil
    final seam = switch ([
      for (final l in laid)
        if (l.shown != l.box) l,
    ]) {
      [..., final right, final left]
          when _hemmed.contains(clothes[left.at].color) && clothes[left.at].color == clothes[right.at].color =>
        Rect.fromLTRB(
          left.shown.right,
          // unter dem Ausschnitt am Hals
          max(left.shown.top, right.shown.top) + 4,
          right.shown.left,
          max(left.shown.bottom, right.shown.bottom),
        ),
      _ => null,
    };
    return Stack(
      children: [
        for (final (:at, :box, :shown) in laid)
          Positioned(
            key: ValueKey(clothes[at].id),
            left: shown.left * unit,
            top: shown.top * unit,
            width: shown.width * unit,
            height: shown.height * unit,
            child: ClipRect(
              clipBehavior: box == shown ? Clip.none : Clip.hardEdge,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned(
                    left: (box.left - shown.left) * unit,
                    top: (box.top - shown.top) * unit,
                    width: box.width * unit,
                    height: box.height * unit,
                    child: switch (shots[at]) {
                      final cut? => Image.file(
                        width > _smallUpTo ? cut.big : cut.small,
                        fit: BoxFit.fill,
                        // die Form bleibt stehen, bis der neue Ausschnitt geladen ist
                        frameBuilder: (_, picture, frame, sync) =>
                            frame == null && !sync && cuts.fresh(clothes[at].photo!) ? _Shape(clothes[at]) : picture,
                        errorBuilder: (_, _, _) => _Shape(clothes[at]),
                      ),
                      null => _Shape(clothes[at]),
                    },
                  ),
                ],
              ),
            ),
          ),
        if (seam != null)
          Positioned(
            left: seam.left * unit,
            top: seam.top * unit,
            width: seam.width * unit,
            height: seam.height * unit,
            child: const ColoredBox(color: _hem),
          ),
      ],
    );
  }
}

// ein Teil für sich: freigestellt, sonst das ganze Foto, sonst das Symbol seiner Art
class ClothPicture extends StatelessWidget {
  const ClothPicture({super.key, required this.cloth, required this.cuts, this.big = false});

  final ClothRow cloth;
  final CutOuts cuts;
  final bool big;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Center(
      child: ListenableBuilder(listenable: cuts, builder: (context, _) => _picture(context)),
    ),
  );

  Widget _picture(BuildContext context) {
    final symbol = Symbol(partSyms[cloth.part]!, size: big ? 120 : 56, ink: Palette.of(context).ink, spark: apricot);
    final photo = cloth.photo;
    final dir = cuts.db.dir;
    if (photo == null || dir == null) return symbol;
    final cut = cuts.of(photo);
    if (!cuts.listed) return const SizedBox();
    // das alte Bild bleibt stehen, bis das neue geladen ist, sonst blitzt es beim Freistellen
    Widget shot(ImageProvider image, {required bool round, required Widget instead}) => ClipRRect(
      borderRadius: coverRadius,
      clipBehavior: round ? Clip.antiAlias : Clip.none,
      child: Image(image: image, gaplessPlayback: true, errorBuilder: (_, _, _) => instead),
    );
    // die kleine Skala macht das Bild rechnerisch größer als den Platz, so füllt auch ein kleines ihn aus
    ImageProvider file(File file) => FileImage(file, scale: 0.1);
    final whole = shot(
      ResizeImage(
        file(File('${dir.path}/$photo')),
        width: ((big ? 240 : 84) * MediaQuery.devicePixelRatioOf(context)).round(),
      ),
      round: true,
      instead: symbol,
    );
    return cut == null ? whole : shot(file(big ? cut.big : cut.small), round: false, instead: whole);
  }
}

const _fabrics = {
  'Schwarz': Color(0xFF1E1F24),
  'Weiß': Color(0xFFFBFBF9),
  'Blau': Color(0xFF3F5C82),
  'Grün': Color(0xFF5E7C6B),
  'Rot': Color(0xFF9C4440),
  'Beige': Color(0xFFC9B592),
};

typedef _Outline = ({double ratio, Size size, Path path});

_Outline _outline(double width, double height, Path path) =>
    (ratio: width / height, size: Size(width, height), path: path);

// steht in der Figur, wo es keinen Ausschnitt gibt
final _shapes = <ClothPart, _Outline>{
  ClothPart.top: _outline(
    100,
    88,
    Path()
      ..moveTo(34, 3)
      ..cubicTo(40, 9, 60, 9, 66, 3)
      ..lineTo(78, 7)
      ..lineTo(99, 27)
      ..lineTo(85, 41)
      ..lineTo(76, 34)
      ..lineTo(77, 86)
      ..quadraticBezierTo(50, 89, 23, 86)
      ..lineTo(24, 34)
      ..lineTo(15, 41)
      ..lineTo(1, 27)
      ..lineTo(22, 7)
      ..close(),
  ),
  ClothPart.layer: _outline(
    104,
    98,
    Path()
      ..moveTo(38, 4)
      ..quadraticBezierTo(52, 10, 66, 4)
      ..lineTo(80, 9)
      ..quadraticBezierTo(88, 13, 91, 32)
      ..lineTo(103, 85)
      ..lineTo(89, 91)
      ..lineTo(80, 50)
      ..lineTo(81, 95)
      ..lineTo(23, 95)
      ..lineTo(24, 50)
      ..lineTo(15, 91)
      ..lineTo(1, 85)
      ..lineTo(13, 32)
      ..quadraticBezierTo(16, 13, 24, 9)
      ..close(),
  ),
  ClothPart.bottom: _outline(
    66,
    156,
    Path()
      ..moveTo(10, 2)
      ..lineTo(56, 2)
      ..quadraticBezierTo(61, 40, 65, 152)
      ..lineTo(40, 152)
      ..lineTo(33, 48)
      ..lineTo(26, 152)
      ..lineTo(1, 152)
      ..quadraticBezierTo(5, 40, 10, 2)
      ..close(),
  ),
  ClothPart.whole: _outline(
    88,
    150,
    Path()
      ..moveTo(29, 2)
      ..lineTo(35, 3)
      ..quadraticBezierTo(44, 20, 53, 3)
      ..lineTo(59, 2)
      ..lineTo(66, 40)
      ..quadraticBezierTo(64, 54, 68, 66)
      ..lineTo(87, 142)
      ..quadraticBezierTo(44, 156, 1, 142)
      ..lineTo(20, 66)
      ..quadraticBezierTo(24, 54, 22, 40)
      ..close(),
  ),
  ClothPart.jacket: _outline(
    104,
    108,
    Path()
      ..moveTo(36, 5)
      ..lineTo(52, 9)
      ..lineTo(68, 5)
      ..lineTo(82, 11)
      ..quadraticBezierTo(89, 15, 92, 34)
      ..lineTo(103, 92)
      ..lineTo(88, 97)
      ..lineTo(81, 54)
      ..lineTo(82, 104)
      ..quadraticBezierTo(52, 108, 22, 104)
      ..lineTo(23, 54)
      ..lineTo(16, 97)
      ..lineTo(1, 92)
      ..lineTo(12, 34)
      ..quadraticBezierTo(15, 15, 22, 11)
      ..close(),
  ),
  ClothPart.shoes: _outline(
    112,
    50,
    Path()
      ..moveTo(3, 6)
      ..quadraticBezierTo(14, 12, 26, 3)
      ..lineTo(52, 17)
      ..quadraticBezierTo(60, 23, 78, 24)
      ..quadraticBezierTo(88, 27, 88, 37)
      ..lineTo(88, 42)
      ..lineTo(3, 42)
      ..quadraticBezierTo(-1, 24, 3, 6)
      ..close()
      ..moveTo(25, 12)
      ..quadraticBezierTo(36, 18, 48, 9)
      ..lineTo(74, 23)
      ..quadraticBezierTo(82, 29, 100, 30)
      ..quadraticBezierTo(110, 33, 110, 43)
      ..lineTo(110, 48)
      ..lineTo(25, 48)
      ..quadraticBezierTo(21, 30, 25, 12)
      ..close(),
  ),
  ClothPart.extra: _outline(
    70,
    58,
    Path()
      ..moveTo(6, 38)
      ..quadraticBezierTo(6, 6, 35, 6)
      ..quadraticBezierTo(64, 6, 64, 38)
      ..lineTo(68, 40)
      ..lineTo(68, 54)
      ..quadraticBezierTo(35, 60, 2, 54)
      ..lineTo(2, 40)
      ..close(),
  ),
};

class _Shape extends StatelessWidget {
  const _Shape(this.cloth);

  final ClothRow cloth;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.infinite,
    painter: _ShapePainter(
      cloth.part,
      _fabrics[cloth.color] ?? const Color(0xFF8E9299),
      hem: _hemmed.contains(cloth.color),
    ),
  );
}

class _ShapePainter extends CustomPainter {
  _ShapePainter(this.part, this.fabric, {required this.hem});

  final ClothPart part;
  final Color fabric;
  final bool hem;

  @override
  void paint(Canvas canvas, Size size) {
    final outline = _shapes[part]!;
    final grown = size.width / outline.size.width;
    canvas.scale(grown, size.height / outline.size.height);
    if (hem) {
      final edge = Paint()
        ..color = _hem
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = 2 / grown;
      canvas.drawPath(outline.path, edge);
    }
    canvas.drawPath(outline.path, Paint()..color = fabric);
  }

  @override
  bool shouldRepaint(_ShapePainter old) => old.part != part || old.fabric != fabric;
}
