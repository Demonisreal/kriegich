import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

// eigener Satz im 48er Raster; ink zeichnet die Form, spark den zweiten Ton darin
enum Sym {
  today(_today),
  tasks(_tasks),
  wake(_wake),
  more(_more),
  pill(_pill, 8.3),
  form(_form, 8),
  therapy(_therapy, 5),
  evening(_evening, 6.4),
  appt(_appt),
  history(_history),
  sun(_sun, 2.75),
  help(_help, 5),
  gear(_gear, 4.5),
  bell(_bell),
  look(_look),
  lock(_lock),
  backup(_backup),
  export(_export, 9),
  update(_update),
  server(_server),
  // Bereiche
  house(_house),
  cutlery(_cutlery),
  body(_body),
  people(_people),
  dots(_dots),
  // Aufgaben, den Titel ordnet task_sym.dart zu
  washer(_washer),
  dishes(_dishes),
  bin(_bin),
  window(_window),
  bed(_bed),
  toilet(_toilet),
  spray(_spray),
  broom(_broom),
  vacuum(_vacuum),
  fridge(_fridge),
  fridgeOpen(_fridgeOpen),
  plant(_plant),
  bowl(_bowl),
  cat(_cat),
  cart(_cart),
  pot(_pot),
  glass(_glass),
  shower(_shower),
  toothbrush(_toothbrush),
  comb(_comb),
  razor(_razor),
  shoe(_shoe),
  hanger(_hanger, 4.5),
  shirt(_shirt, 4),
  hoodie(_hoodie, 4),
  trousers(_trousers, 10),
  dress(_dress, 8),
  jacket(_jacket, 4),
  hat(_hat),
  dumbbell(_dumbbell),
  book(_book),
  album(_album, 4.5),
  phone(_phone),
  doctor(_doctor),
  letter(_letter),
  parcel(_parcel),
  bill(_bill),
  door(_door),
  plan(_plan, 8),
  way(_way, 5.5),
  peak(_peak, 4),
  week(_week),
  suitcase(_suitcase),
  backpack(_backpack, 7),
  lantern(_lantern, 11),
  bench(_bench, 4),
  armchair(_armchair, 4),
  logs(_logs, 5),
  stove(_stove, 7),
  // Fragebögen und Weckmusik
  cloud(_cloud, 5),
  heart(_heart, 5),
  bolt(_bolt, 10),
  music(_music, 7),
  gift(_gift, 5),
  bulb(_bulb, 9.5),
  screen(_screen, 4.5),
  films(_films, 5),
  lens(_lens, 5.5),
  jar(_jar, 9),
  tag(_tag, 8),
  lamp(_lamp, 8.5),
  wall(_wall, 4.5),
  car(_car),
  mugs(_mugs, 3.5),
  plaster(_plaster, 4),
  meter(_meter, 5),
  sky(_sky, 3.5);

  const Sym(this._draw, [this.left = 6]);

  final void Function(_Pen pen) _draw;
  // so weit rechts vom Rand des Rasters beginnt die Form
  final double left;
}

// Schmuck neben einem Wort, darum nie für TalkBack
class Symbol extends StatelessWidget {
  const Symbol(this.sym, {super.key, required this.size, required this.ink, required this.spark});

  final Sym sym;
  final double size;
  final Color ink;
  final Color spark;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: CustomPaint(size: Size.square(size), painter: _SymbolPainter(sym, ink, spark)),
  );
}

class _SymbolPainter extends CustomPainter {
  _SymbolPainter(this.sym, this.ink, this.spark);

  final Sym sym;
  final Color ink;
  final Color spark;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 48);
    sym._draw(_Pen(canvas, ink, spark));
  }

  @override
  bool shouldRepaint(_SymbolPainter old) => old.sym != sym || old.ink != ink || old.spark != spark;
}

class _Pen {
  _Pen(this.canvas, this.ink, this.spark);

  final Canvas canvas;
  final Color ink;
  final Color spark;

  void fill(Path path, [Color? color]) => canvas.drawPath(path, Paint()..color = color ?? ink);

  void box(double x, double y, double w, double h, double r, [Color? color]) =>
      canvas.drawRRect(RRect.fromLTRBR(x, y, x + w, y + h, Radius.circular(r)), Paint()..color = color ?? ink);

  void dot(double x, double y, double r, [Color? color]) =>
      canvas.drawCircle(Offset(x, y), r, Paint()..color = color ?? ink);

  void line(Path path, double width, [Color? color, StrokeCap cap = StrokeCap.round]) => canvas.drawPath(
    path,
    Paint()
      ..color = color ?? ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = cap
      ..strokeJoin = StrokeJoin.round,
  );

  // Vieleck mit runden Ecken, der Rand liegt um round / 2 außen
  void shape(List<(double, double)> points, double round, [Color? color]) {
    final path = Path()..addPolygon([for (final (x, y) in points) Offset(x, y)], true);
    fill(path, color);
    line(path, round, color);
  }

  // alles in draw um die Mitte gedreht, im Uhrzeigersinn
  void tilt(double degrees, void Function() draw) {
    canvas
      ..save()
      ..translate(24, 24)
      ..rotate(degrees * math.pi / 180)
      ..translate(-24, -24);
    draw();
    canvas.restore();
  }

  void star(double x, double y, double r) => fill(
    Path()
      ..moveTo(x, y - r)
      ..quadraticBezierTo(x + r * .2, y - r * .2, x + r, y)
      ..quadraticBezierTo(x + r * .2, y + r * .2, x, y + r)
      ..quadraticBezierTo(x - r * .2, y + r * .2, x - r, y)
      ..quadraticBezierTo(x - r * .2, y - r * .2, x, y - r)
      ..close(),
    spark,
  );

  // Kreis aus gleichen Stücken, die im Bogenmaß bei `from` beginnen
  void dashes(double r, double width, int count, {required double from, required double sweep, Color? color}) {
    final ring = Path();
    for (var i = 0; i < count; i++) {
      ring.addArc(Rect.fromCircle(center: const Offset(24, 24), radius: r), from + i * 2 * math.pi / count, sweep);
    }
    line(ring, width, color, StrokeCap.butt);
  }
}

Path _strokes(List<List<(double, double)>> strokes) {
  final path = Path();
  for (final points in strokes) {
    path.addPolygon([for (final (x, y) in points) Offset(x, y)], false);
  }
  return path;
}

void _today(_Pen pen) {
  final house = Path()
    ..moveTo(7, 22)
    ..lineTo(24, 7)
    ..lineTo(41, 22)
    ..lineTo(41, 38)
    ..arcToPoint(const Offset(36, 43), radius: const Radius.circular(5))
    ..lineTo(12, 43)
    ..arcToPoint(const Offset(7, 38), radius: const Radius.circular(5))
    ..close();
  pen
    ..fill(house)
    ..line(house, 3)
    ..line(
      _strokes([
        [(17, 29), (22, 34), (31, 24.5)],
      ]),
      4.2,
      pen.spark,
    );
}

void _tasks(_Pen pen) => pen.line(
  _strokes([
    [(6, 13), (10, 17), (17, 9)],
    [(6, 33), (10, 37), (17, 29)],
    [(25, 14), (42, 14)],
    [(25, 34), (42, 34)],
  ]),
  5,
);

void _wake(_Pen pen) => pen
  ..dot(24, 26, 16)
  ..line(
    _strokes([
      [(6, 13), (13, 7)],
      [(42, 13), (35, 7)],
    ]),
    5,
  )
  ..line(
    _strokes([
      [(24, 17), (24, 26), (30, 30)],
    ]),
    4,
    pen.spark,
  );

void _more(_Pen pen) => pen
  ..box(6, 6, 16, 16, 5)
  ..box(26, 6, 16, 16, 5)
  ..box(6, 26, 16, 16, 5)
  ..box(26, 26, 16, 16, 8);

void _pill(_Pen pen) => pen.tilt(
  -45,
  () => pen
    ..box(6, 14, 36, 20, 10)
    ..fill(
      Path()
        ..moveTo(24, 16.5)
        ..lineTo(32, 16.5)
        ..arcToPoint(const Offset(32, 31.5), radius: const Radius.circular(7.5))
        ..lineTo(24, 31.5)
        ..close(),
      pen.spark,
    )
    ..line(
      _strokes([
        [(13, 21.5), (19, 21.5)],
      ]),
      3,
      pen.spark.withValues(alpha: 0.55),
    ),
);

void _form(_Pen pen) => pen
  ..box(8, 5, 32, 38, 7)
  ..line(
    _strokes([
      [(14.5, 17), (17.5, 20), (22.5, 14.5)],
      [(14.5, 30.5), (17.5, 33.5), (22.5, 28)],
      [(28.5, 18), (33.5, 18)],
      [(28.5, 31.5), (33.5, 31.5)],
    ]),
    3.6,
    pen.spark,
  );

void _therapy(_Pen pen) => pen
  ..box(5, 6, 38, 29, 10)
  ..fill(
    Path()
      ..moveTo(12, 30)
      ..lineTo(12, 43)
      ..lineTo(25, 33)
      ..close(),
  )
  ..line(
    _strokes([
      [(14.5, 16.5), (33.5, 16.5)],
      [(14.5, 25), (26, 25)],
    ]),
    3.6,
    pen.spark,
  );

void _evening(_Pen pen) => pen
  ..fill(
    Path()
      ..moveTo(29, 5.5)
      ..arcToPoint(const Offset(42.5, 32.5), radius: const Radius.circular(19), largeArc: true, clockwise: false)
      ..arcToPoint(const Offset(29, 5.5), radius: const Radius.circular(16))
      ..close(),
  )
  ..star(37, 13.5, 7)
  ..star(41.5, 25, 4.5);

void _appt(_Pen pen) => pen
  ..box(6, 9, 36, 33, 8)
  ..line(
    _strokes([
      [(15, 5), (15, 13)],
      [(33, 5), (33, 13)],
    ]),
    5,
  )
  ..line(
    _strokes([
      [(12, 19.5), (36, 19.5)],
    ]),
    3,
    pen.spark.withValues(alpha: 0.55),
  )
  ..dot(31, 31, 5, pen.spark);

void _way(_Pen pen) => pen
  ..line(
    Path()
      ..moveTo(9, 39)
      ..lineTo(27, 39)
      ..arcToPoint(const Offset(27, 25), radius: const Radius.circular(7), clockwise: false)
      ..lineTo(19, 25)
      ..arcToPoint(const Offset(19, 11), radius: const Radius.circular(7))
      ..lineTo(28, 11),
    7,
  )
  ..dot(37, 11, 6, pen.spark);

void _peak(_Pen pen) => pen
  ..shape([(6, 39), (29, 11), (42, 39)], 4)
  ..shape([(28.8, 15.6), (33.4, 26), (29.8, 23.6), (26, 28.2), (24.4, 24.8), (20.8, 25.6)], 1.6, pen.spark);

void _week(_Pen pen) => pen
  ..box(5, 7, 38, 9, 4.5)
  ..box(5, 20, 10.5, 21, 4)
  ..box(18.8, 20, 10.5, 12, 4)
  ..box(32.5, 20, 10.5, 17, 4, pen.spark);

void _history(_Pen pen) => pen
  ..box(6, 26, 9.5, 16, 4)
  ..box(19.3, 17, 9.5, 25, 4)
  ..box(32.5, 6, 9.5, 36, 4, pen.spark);

void _sun(_Pen pen) => pen
  ..dot(24, 24, 10)
  ..line(
    _strokes([
      [(24, 5), (24, 8)],
      [(24, 40), (24, 43)],
      [(5, 24), (8, 24)],
      [(40, 24), (43, 24)],
      [(10.6, 10.6), (12.7, 12.7)],
      [(35.3, 35.3), (37.4, 37.4)],
      [(10.6, 37.4), (12.7, 35.3)],
      [(35.3, 12.7), (37.4, 10.6)],
    ]),
    4.5,
  )
  ..line(
    Path()
      ..moveTo(19.8, 25.5)
      ..quadraticBezierTo(24, 29.5, 28.2, 25.5),
    3,
    pen.spark,
  );

void _help(_Pen pen) => pen
  ..dashes(13.5, 11, 1, from: 0, sweep: 2 * math.pi)
  ..dashes(13.5, 11, 4, from: math.pi / 4 - 0.304, sweep: 0.607, color: pen.spark);

void _gear(_Pen pen) => pen
  ..dashes(16.5, 6, 8, from: 0, sweep: 7.2 / 16.5)
  ..dashes(10, 8, 1, from: 0, sweep: 2 * math.pi);

void _bell(_Pen pen) {
  final bell = Path()
    ..moveTo(24, 5)
    ..arcToPoint(const Offset(37, 18), radius: const Radius.circular(13))
    ..lineTo(37, 27)
    ..lineTo(41, 34)
    ..lineTo(7, 34)
    ..lineTo(11, 27)
    ..lineTo(11, 18)
    ..arcToPoint(const Offset(24, 5), radius: const Radius.circular(13))
    ..close();
  pen
    ..fill(bell)
    ..line(bell, 3)
    ..line(
      Path()
        ..moveTo(19, 41)
        ..quadraticBezierTo(24, 45, 29, 41),
      4,
    );
}

void _look(_Pen pen) => pen
  ..dot(24, 24, 18)
  ..fill(
    Path()
      ..moveTo(24, 10)
      ..arcToPoint(const Offset(24, 38), radius: const Radius.circular(14))
      ..close(),
    pen.spark,
  );

void _lock(_Pen pen) => pen
  ..box(8, 20, 32, 23, 7)
  ..line(
    Path()
      ..moveTo(15, 21)
      ..lineTo(15, 16)
      ..arcToPoint(const Offset(33, 16), radius: const Radius.circular(9))
      ..lineTo(33, 21),
    5,
    null,
    StrokeCap.butt,
  )
  ..dot(24, 31, 3.6, pen.spark);

void _backup(_Pen pen) => pen
  ..fill(
    Path()
      ..moveTo(24, 4)
      ..lineTo(40, 10)
      ..lineTo(40, 23)
      ..cubicTo(40, 33, 33, 40, 24, 44)
      ..cubicTo(15, 40, 8, 33, 8, 23)
      ..lineTo(8, 10)
      ..close(),
  )
  ..line(
    _strokes([
      [(16.5, 23.5), (22, 29), (32, 18.5)],
    ]),
    4.2,
    pen.spark,
  );

void _server(_Pen pen) => pen
  ..box(6, 7, 36, 15.5, 5)
  ..box(6, 25.5, 36, 15.5, 5)
  ..dot(14, 14.75, 2.6, pen.spark)
  ..dot(14, 33.25, 2.6, pen.spark);

void _export(_Pen pen) => pen
  ..box(9, 5, 30, 38, 6)
  ..line(
    _strokes([
      [(24, 34), (24, 16)],
      [(16.5, 23), (24, 15.5), (31.5, 23)],
    ]),
    4,
    pen.spark,
  );

void _update(_Pen pen) => pen
  ..dot(24, 24, 19)
  ..line(
    _strokes([
      [(24, 14), (24, 32)],
      [(16.5, 25), (24, 32.5), (31.5, 25)],
    ]),
    4.2,
    pen.spark,
  );

void _house(_Pen pen) => pen
  ..shape([(8, 21.5), (24, 7.5), (40, 21.5), (40, 41), (8, 41)], 4)
  ..box(19, 25, 10, 13, 2.5, pen.spark);

void _cutlery(_Pen pen) => pen
  ..line(
    _strokes([
      [(8, 7), (8, 15)],
      [(14.5, 7), (14.5, 41)],
      [(21, 7), (21, 15)],
    ]),
    3.6,
  )
  ..line(
    Path()
      ..moveTo(8, 15)
      ..arcToPoint(const Offset(21, 15), radius: const Radius.circular(6.5), clockwise: false),
    3.6,
  )
  ..line(
    _strokes([
      [(14.5, 24), (14.5, 40)],
      [(34, 28), (34, 40)],
    ]),
    5.5,
  )
  ..fill(
    Path()
      ..moveTo(31.2, 5)
      ..cubicTo(38, 7, 41, 15, 40.5, 28)
      ..lineTo(31.2, 28)
      ..close(),
  );

void _body(_Pen pen) => pen
  ..dot(24, 9.5, 5.5)
  ..line(
    Path()
      ..moveTo(8, 13)
      ..quadraticBezierTo(14, 21, 24, 21)
      ..quadraticBezierTo(34, 21, 40, 13),
    5,
  )
  ..line(
    _strokes([
      [(24, 23), (24, 30)],
    ]),
    9,
  )
  ..line(
    _strokes([
      [(22.5, 30), (16, 41.5)],
      [(25.5, 30), (32, 41.5)],
    ]),
    5.5,
  );

void _people(_Pen pen) => pen
  ..dot(18, 15.5, 7.5)
  ..fill(
    Path()
      ..moveTo(5, 41)
      ..lineTo(5, 39)
      ..arcToPoint(const Offset(31, 39), radius: const Radius.circular(13))
      ..lineTo(31, 41)
      ..close(),
  )
  ..dot(34.5, 17.5, 5.8)
  ..fill(
    Path()
      ..moveTo(33, 27)
      ..cubicTo(40, 26, 44, 31, 44, 38)
      ..lineTo(44, 41)
      ..lineTo(35, 41)
      ..cubicTo(35.5, 35, 35, 31, 31, 27.5)
      ..close(),
  );

void _dots(_Pen pen) => pen
  ..dot(9, 24, 5)
  ..dot(24, 24, 5)
  ..dot(39, 24, 5);

void _washer(_Pen pen) => pen
  ..box(7, 5, 34, 38, 7)
  ..dot(24, 27.5, 10, pen.spark)
  ..line(
    Path()
      ..moveTo(17.5, 28)
      ..quadraticBezierTo(20.8, 24, 24, 28)
      ..quadraticBezierTo(27.2, 32, 30.5, 28),
    3,
  )
  ..dot(14, 11.5, 2.3, pen.spark)
  ..line(
    _strokes([
      [(26, 11.5), (34, 11.5)],
    ]),
    3,
    pen.spark,
  );

void _dishes(_Pen pen) => pen
  ..line(
    _strokes([
      [(6, 30), (42, 30)],
    ]),
    4.4,
  )
  ..shape([(10, 31), (38, 31), (35.5, 41), (12.5, 41)], 4)
  ..fill(
    Path()
      ..moveTo(9.5, 25)
      ..arcToPoint(const Offset(24.5, 25), radius: const Radius.circular(12), largeArc: true)
      ..close(),
  )
  ..line(Path()..addOval(Rect.fromCircle(center: const Offset(17, 15.8), radius: 6.6)), 2.6, pen.spark)
  ..line(
    Path()
      ..moveTo(39.5, 29)
      ..lineTo(39.5, 10)
      ..arcToPoint(const Offset(31.5, 10), radius: const Radius.circular(4), clockwise: false)
      ..lineTo(31.5, 13),
    4.2,
  )
  ..dot(31.5, 21.5, 2.3);

void _bin(_Pen pen) => pen
  ..shape([(12.5, 18), (35.5, 18), (33.5, 41), (14.5, 41)], 4)
  ..line(
    _strokes([
      [(8.5, 11.5), (39.5, 11.5)],
    ]),
    5,
  )
  ..line(
    _strokes([
      [(20, 10), (20, 6.5), (28, 6.5), (28, 10)],
    ]),
    3.6,
  )
  ..line(
    _strokes([
      [(20, 23), (20.6, 36)],
      [(28, 23), (27.4, 36)],
    ]),
    3,
    pen.spark,
  );

void _window(_Pen pen) => pen
  ..box(5, 5, 26, 35, 3.5)
  ..box(9.2, 9.2, 17.6, 11.2, 1.5, pen.spark)
  ..box(9.2, 24, 17.6, 11.8, 1.5, pen.spark)
  ..shape([(31, 7), (42, 11), (42, 42), (31, 38)], 4)
  ..shape([(34, 13.3), (39, 15.2), (39, 23.5), (34, 21.7)], 1, pen.spark)
  ..shape([(34, 26.2), (39, 28), (39, 37), (34, 34.7)], 1, pen.spark);

void _bed(_Pen pen) => pen
  ..line(
    _strokes([
      [(6.5, 10), (6.5, 40)],
      [(41.5, 30), (41.5, 40)],
    ]),
    5,
  )
  ..box(6.5, 27, 37.5, 9, 3)
  ..box(11.5, 16.5, 11, 8, 4)
  ..fill(
    Path()
      ..moveTo(25.5, 24.5)
      ..lineTo(25.5, 16)
      ..lineTo(36, 16)
      ..arcToPoint(const Offset(44, 24), radius: const Radius.circular(8))
      ..lineTo(44, 24.5)
      ..close(),
  );

void _toilet(_Pen pen) => pen
  ..box(7, 5, 13, 24, 4)
  ..line(
    _strokes([
      [(12, 11), (15, 11)],
    ]),
    3,
    pen.spark,
  )
  ..line(
    _strokes([
      [(9.5, 25.5), (40, 25.5)],
    ]),
    5,
  )
  ..fill(
    Path()
      ..moveTo(12, 30)
      ..lineTo(40, 30)
      ..cubicTo(39, 36, 34, 37, 30, 38)
      ..lineTo(31, 43)
      ..lineTo(14, 43)
      ..close(),
  );

void _spray(_Pen pen) => pen
  ..shape([(17, 5), (32, 5), (32, 13), (20, 13)], 3)
  ..line(
    Path()
      ..moveTo(18, 12)
      ..quadraticBezierTo(18, 17, 14.5, 19.5),
    3.4,
  )
  ..box(22, 13, 9, 7, 0)
  ..fill(
    Path()
      ..moveTo(22, 19)
      ..lineTo(31, 19)
      ..cubicTo(37, 22, 39, 25, 39, 30)
      ..lineTo(39, 38)
      ..arcToPoint(const Offset(34, 43), radius: const Radius.circular(5))
      ..lineTo(20, 43)
      ..arcToPoint(const Offset(15, 38), radius: const Radius.circular(5))
      ..lineTo(15, 30)
      ..cubicTo(15, 25, 17, 22, 22, 19)
      ..close(),
  )
  ..box(20, 29, 14, 8, 2, pen.spark)
  ..dot(9.5, 8, 2.2)
  ..dot(4.5, 4.5, 2)
  ..dot(4.5, 11.5, 2);

void _broom(_Pen pen) => pen.tilt(
  35,
  () => pen
    ..line(
      _strokes([
        [(24, 2), (24, 22)],
      ]),
      4.6,
    )
    ..box(15, 21, 18, 6.5, 2.5)
    ..shape([(17, 31), (31, 31), (35.5, 43), (12.5, 43)], 3)
    ..line(
      _strokes([
        [(21, 34.5), (20.2, 40.5)],
        [(27, 34.5), (27.8, 40.5)],
      ]),
      2.6,
      pen.spark,
    ),
);

void _vacuum(_Pen pen) => pen
  ..fill(
    Path()
      ..moveTo(4, 37)
      ..lineTo(4, 35)
      ..arcToPoint(const Offset(26, 35), radius: const Radius.circular(11))
      ..lineTo(26, 41)
      ..lineTo(8, 41)
      ..arcToPoint(const Offset(4, 37), radius: const Radius.circular(4))
      ..close(),
  )
  ..dot(12.5, 35.5, 4, pen.spark)
  ..line(
    Path()
      ..moveTo(15, 26)
      ..cubicTo(15, 6, 29, 3, 32, 11)
      ..lineTo(38, 37),
    4.4,
  )
  ..box(30.5, 36.5, 14.5, 6, 2.5);

void _fridge(_Pen pen) => pen
  ..box(10, 4, 28, 38, 6)
  ..line(
    _strokes([
      [(16, 41), (16, 44)],
      [(32, 41), (32, 44)],
    ]),
    4,
    null,
    StrokeCap.butt,
  )
  ..line(
    _strokes([
      [(15, 18), (33, 18)],
      [(16.5, 10), (16.5, 12)],
      [(16.5, 24), (16.5, 31)],
    ]),
    3,
    pen.spark,
  );

void _fridgeOpen(_Pen pen) => pen
  ..box(5, 5, 24, 37, 5)
  ..box(9.5, 9.5, 15, 28, 1.5, pen.spark)
  ..line(
    _strokes([
      [(9.5, 19), (24.5, 19)],
      [(9.5, 28.5), (24.5, 28.5)],
    ]),
    3,
    null,
    StrokeCap.butt,
  )
  ..shape([(33.5, 7), (41.5, 11), (41.5, 44), (33.5, 40)], 3)
  ..line(
    _strokes([
      [(38, 23), (38, 30)],
    ]),
    2.6,
    pen.spark,
  );

void _plant(_Pen pen) => pen
  ..shape([(12.5, 31), (35.5, 31), (33, 42), (15, 42)], 3)
  ..line(
    _strokes([
      [(24, 30), (24, 16)],
    ]),
    3.8,
  )
  ..fill(
    Path()
      ..moveTo(24, 25)
      ..cubicTo(12, 25, 7, 18, 7, 10)
      ..cubicTo(18, 10, 24, 15, 24, 25)
      ..close(),
  )
  ..fill(
    Path()
      ..moveTo(24, 19)
      ..cubicTo(24, 10, 30, 4, 41, 4)
      ..cubicTo(41, 14, 35, 19, 24, 19)
      ..close(),
  )
  ..line(
    _strokes([
      [(17, 36.5), (31, 36.5)],
    ]),
    3,
    pen.spark,
  );

void _bowl(_Pen pen) => pen
  ..shape([(9, 24), (39, 24), (42, 41), (6, 41)], 4)
  ..dot(14, 17.5, 3.8)
  ..dot(20, 13, 4.2)
  ..dot(28, 13, 4.2)
  ..dot(34, 17.5, 3.8)
  ..dot(24, 18, 5)
  ..dot(24, 36.5, 3.9, pen.spark)
  ..dot(17.5, 32.5, 2.3, pen.spark)
  ..dot(24, 29, 2.3, pen.spark)
  ..dot(30.5, 32.5, 2.3, pen.spark);

void _cat(_Pen pen) => pen
  ..shape([(9, 7.5), (19, 14), (9, 24)], 3)
  ..shape([(39, 7.5), (29, 14), (39, 24)], 3)
  ..fill(Path()..addOval(const Rect.fromLTRB(6.5, 11.5, 41.5, 42)))
  ..dot(17, 25, 2.6, pen.spark)
  ..dot(31, 25, 2.6, pen.spark)
  ..shape([(22.6, 31), (25.4, 31), (24, 32.6)], 2, pen.spark)
  ..line(
    _strokes([
      [(11, 32), (16.5, 33)],
      [(37, 32), (31.5, 33)],
    ]),
    2.4,
    pen.spark,
  );

void _cart(_Pen pen) => pen
  ..line(
    _strokes([
      [(4.5, 8), (10, 8), (15.5, 32), (37, 32)],
    ]),
    4.2,
  )
  ..shape([(13, 14.5), (41.5, 14.5), (37.5, 26), (15.5, 26)], 3)
  ..dot(18.5, 40, 3.8)
  ..dot(34, 40, 3.8)
  ..line(
    _strokes([
      [(22.5, 17.5), (23.2, 23)],
      [(32, 17.5), (31, 23)],
    ]),
    2.8,
    pen.spark,
  );

void _pot(_Pen pen) => pen
  ..fill(
    Path()
      ..moveTo(8, 22)
      ..lineTo(40, 22)
      ..lineTo(40, 36)
      ..arcToPoint(const Offset(33, 43), radius: const Radius.circular(7))
      ..lineTo(15, 43)
      ..arcToPoint(const Offset(8, 36), radius: const Radius.circular(7))
      ..close(),
  )
  ..line(
    _strokes([
      [(4.5, 28), (43.5, 28)],
    ]),
    5,
  )
  ..fill(
    Path()
      ..moveTo(8, 18.5)
      ..quadraticBezierTo(10, 10, 24, 10)
      ..quadraticBezierTo(38, 10, 40, 18.5)
      ..close(),
  )
  ..dot(24, 7.5, 3.4)
  ..line(
    _strokes([
      [(15, 30), (15, 35)],
    ]),
    3.2,
    pen.spark,
  );

void _glass(_Pen pen) => pen
  ..shape([(11, 7), (37, 7), (34, 41), (14, 41)], 4)
  ..fill(
    Path()
      ..moveTo(14, 10)
      ..lineTo(34, 10)
      ..lineTo(33, 20)
      ..quadraticBezierTo(28.5, 24, 24, 20)
      ..quadraticBezierTo(19.5, 16, 15, 20)
      ..close(),
    pen.spark,
  );

void _shower(_Pen pen) => pen
  ..line(
    Path()
      ..moveTo(7, 42)
      ..lineTo(7, 14)
      ..arcToPoint(const Offset(28, 14), radius: const Radius.circular(10.5)),
    4.6,
  )
  ..fill(
    Path()
      ..moveTo(15, 24)
      ..arcToPoint(const Offset(41, 24), radius: const Radius.circular(13))
      ..close(),
  )
  ..line(
    _strokes([
      [(18.5, 30), (17.5, 33)],
      [(28, 30), (28, 33)],
      [(37.5, 30), (38.5, 33)],
      [(16, 39.5), (15, 42.5)],
      [(28, 39.5), (28, 42.5)],
      [(40, 39.5), (41, 42.5)],
    ]),
    3.6,
  );

void _toothbrush(_Pen pen) => pen.tilt(
  -45,
  () => pen
    ..box(-2, 23.5, 27, 8.5, 4.2)
    ..box(22, 25, 27, 5.5, 2.7)
    ..box(30, 12.5, 17, 14, 2)
    ..line(
      _strokes([
        [(35.7, 16.5), (35.7, 21.5)],
        [(41.3, 16.5), (41.3, 21.5)],
      ]),
      2.4,
      pen.spark,
    ),
);

void _comb(_Pen pen) => pen.tilt(
  -25,
  () => pen
    ..fill(
      Path()
        ..moveTo(4, 23)
        ..lineTo(4, 17)
        ..quadraticBezierTo(24, 5, 44, 17)
        ..lineTo(44, 23)
        ..close(),
    )
    ..line(
      _strokes([
        [(5.8, 20), (5.8, 36)],
        for (var x = 11.9; x < 40; x += 6.1) [(x, 20), (x, 36)],
        [(42.2, 20), (42.2, 36)],
      ]),
      3.4,
    ),
);

void _razor(_Pen pen) => pen.tilt(
  35,
  () => pen
    ..box(8.5, 5, 31, 13, 4)
    ..line(
      _strokes([
        [(14, 9.4), (34, 9.4)],
        [(14, 14), (34, 14)],
      ]),
      2.2,
      pen.spark,
    )
    ..shape([(18, 18), (30, 18), (26, 24), (22, 24)], 2)
    ..box(20.5, 21, 7, 24, 3.5),
);

void _shoe(_Pen pen) => pen
  ..fill(
    Path()
      ..moveTo(5, 11)
      ..quadraticBezierTo(11, 15, 17, 9)
      ..cubicTo(22, 16, 27, 22, 35, 24.5)
      ..cubicTo(41, 26.5, 44, 29, 44, 33.5)
      ..lineTo(5, 33.5)
      ..close(),
  )
  ..line(
    _strokes([
      [(6.5, 39.5), (42, 39.5)],
    ]),
    4.6,
  )
  ..line(
    _strokes([
      [(17.8, 16), (14, 19.8)],
      [(22.8, 21), (19, 24.8)],
    ]),
    2.8,
    pen.spark,
  );

void _hanger(_Pen pen) => pen
  ..line(
    Path()
      ..moveTo(18.5, 12.5)
      ..arcToPoint(const Offset(24, 18), radius: const Radius.circular(5.5), largeArc: true)
      ..lineTo(24, 21),
    3.6,
  )
  ..shape([(24, 22), (41, 34), (41, 37), (7, 37), (7, 34)], 4.6)
  ..shape([(24, 28.5), (31, 33), (17, 33)], 1.6, pen.spark);

void _shirt(_Pen pen) => pen
  ..shape([(16, 7), (32, 7), (43, 14), (38.5, 23), (34, 21), (34, 41), (14, 41), (14, 21), (9.5, 23), (5, 14)], 3)
  ..line(
    Path()
      ..moveTo(18, 6.8)
      ..quadraticBezierTo(24, 16, 30, 6.8),
    3,
    pen.spark,
    StrokeCap.butt,
  );

void _hoodie(_Pen pen) => pen
  ..shape([(16, 10), (32, 10), (42.5, 18), (42.5, 37), (36, 37), (35, 41), (13, 41), (12, 37), (5.5, 37), (5.5, 18)], 3)
  ..dot(24, 12.5, 9)
  ..dot(24, 13, 5, pen.spark)
  ..line(
    _strokes([
      [(17, 33.5), (31, 33.5)],
    ]),
    3.4,
    pen.spark,
  );

void _trousers(_Pen pen) => pen
  ..shape([(12.5, 6.5), (35.5, 6.5), (38, 41.5), (28.5, 41.5), (24, 21), (19.5, 41.5), (10, 41.5)], 3)
  ..line(
    _strokes([
      [(13.5, 13), (34.5, 13)],
    ]),
    2.6,
    pen.spark,
  );

void _dress(_Pen pen) => pen
  ..shape([(16.5, 6), (20, 12), (28, 12), (31.5, 6), (33, 16), (30, 22), (39, 41), (9, 41), (18, 22), (15, 16)], 3)
  ..line(
    _strokes([
      [(19.5, 22.5), (28.5, 22.5)],
    ]),
    3,
    pen.spark,
  );

void _jacket(_Pen pen) => pen
  ..shape([(16, 7), (32, 7), (42.5, 13), (42.5, 36), (36, 36), (36, 41), (12, 41), (12, 36), (5.5, 36), (5.5, 13)], 3)
  ..line(
    _strokes([
      [(24, 14), (24, 42.5)],
      [(18, 7), (24, 14), (30, 7)],
    ]),
    2.6,
    pen.spark,
    StrokeCap.butt,
  )
  ..dot(18.5, 28, 1.9, pen.spark)
  ..dot(29.5, 28, 1.9, pen.spark);

void _hat(_Pen pen) => pen
  ..dot(24, 8.5, 4.6)
  ..fill(
    Path()
      ..moveTo(8.5, 31)
      ..cubicTo(8.5, 5, 39.5, 5, 39.5, 31)
      ..close(),
  )
  ..box(6, 30, 36, 11.5, 4.5)
  ..line(
    _strokes([
      [(14, 35.8), (14, 35.8)],
      [(20.7, 35.8), (20.7, 35.8)],
      [(27.3, 35.8), (27.3, 35.8)],
      [(34, 35.8), (34, 35.8)],
    ]),
    3.2,
    pen.spark,
  );

void _dumbbell(_Pen pen) => pen.tilt(
  -30,
  () => pen
    ..line(
      _strokes([
        [(4, 24), (44, 24)],
      ]),
      5,
    )
    ..box(8, 11, 9, 26, 3.5)
    ..box(31, 11, 9, 26, 3.5)
    ..box(2.5, 16, 7, 16, 3)
    ..box(38.5, 16, 7, 16, 3),
);

void _book(_Pen pen) => pen
  ..fill(
    Path()
      ..moveTo(24, 13)
      ..cubicTo(18, 8, 11, 7, 4, 8)
      ..lineTo(4, 37)
      ..cubicTo(11, 36, 18, 37, 24, 42)
      ..cubicTo(30, 37, 37, 36, 44, 37)
      ..lineTo(44, 8)
      ..cubicTo(37, 7, 30, 8, 24, 13)
      ..close(),
  )
  ..line(
    _strokes([
      [(24, 17.5), (24, 37)],
      [(10.5, 16), (17.5, 18)],
      [(10.5, 25), (17.5, 27)],
      [(37.5, 16), (30.5, 18)],
      [(37.5, 25), (30.5, 27)],
    ]),
    2.8,
    pen.spark,
  );

void _phone(_Pen pen) => pen
  ..line(
    Path()
      ..moveTo(10.5, 12)
      ..cubicTo(10.5, 26, 22, 37.5, 36, 37.5),
    8,
  )
  ..line(
    _strokes([
      [(12, 10.5), (15.5, 16)],
      [(32, 32.5), (37.5, 36)],
    ]),
    11,
  );

void _doctor(_Pen pen) => pen
  ..box(5, 14, 38, 28, 6)
  ..line(
    _strokes([
      [(17, 14), (17, 8), (31, 8), (31, 14)],
    ]),
    4.4,
  )
  ..line(
    _strokes([
      [(24, 21), (24, 35)],
      [(17, 28), (31, 28)],
    ]),
    5,
    pen.spark,
  );

void _door(_Pen pen) => pen
  ..box(11, 5, 26, 38, 5)
  ..box(16.5, 11, 15, 11, 2.5, pen.spark)
  ..dot(30, 29, 2.4, pen.spark)
  ..line(
    _strokes([
      [(8, 41), (40, 41)],
    ]),
    4,
  );

void _plan(_Pen pen) => pen
  ..box(8, 5, 32, 38, 7)
  ..fill(
    Path()
      ..moveTo(24, 25.5)
      ..cubicTo(18.5, 21.8, 16, 18.8, 16, 15.6)
      ..cubicTo(16, 10.6, 22, 9.6, 24, 13.6)
      ..cubicTo(26, 9.6, 32, 10.6, 32, 15.6)
      ..cubicTo(32, 18.8, 29.5, 21.8, 24, 25.5)
      ..close(),
    pen.spark,
  )
  ..line(
    _strokes([
      [(15, 31), (33, 31)],
      [(15, 37), (26, 37)],
    ]),
    3,
    pen.spark,
  );

void _album(_Pen pen) => pen
  ..box(4.5, 8, 39, 32, 6)
  ..dot(15.5, 18, 3.6, pen.spark)
  ..line(
    _strokes([
      [(11, 33.5), (19.5, 25.5), (24.5, 30), (32, 20.5), (37.5, 27)],
    ]),
    3.6,
    pen.spark,
  );

void _suitcase(_Pen pen) => pen
  ..box(7, 13, 34, 27, 6)
  ..line(
    _strokes([
      [(17, 13), (17, 6.5), (31, 6.5), (31, 13)],
    ]),
    4.4,
  )
  ..line(
    _strokes([
      [(17, 20.5), (17, 32.5)],
      [(31, 20.5), (31, 32.5)],
    ]),
    3.6,
    pen.spark,
  )
  ..dot(14.5, 42, 2.8)
  ..dot(33.5, 42, 2.8);

void _backpack(_Pen pen) => pen
  ..line(
    _strokes([
      [(19, 9), (19, 4.5), (29, 4.5), (29, 9)],
    ]),
    3.6,
  )
  ..box(10, 8, 28, 36, 10)
  ..box(6, 25, 6, 14, 3)
  ..box(36, 25, 6, 14, 3)
  ..box(15.5, 26, 17, 12, 3, pen.spark)
  ..line(
    _strokes([
      [(17, 17), (31, 17)],
    ]),
    3.6,
    pen.spark,
  );

void _letter(_Pen pen) => pen
  ..box(4.5, 9, 39, 30, 5.5)
  ..line(
    _strokes([
      [(10.5, 15.5), (24, 26.5), (37.5, 15.5)],
    ]),
    3.6,
    pen.spark,
  );

void _parcel(_Pen pen) => pen
  ..shape([(24, 6), (40.5, 14), (40.5, 34), (24, 42), (7.5, 34), (7.5, 14)], 4)
  ..line(
    _strokes([
      [(11, 16.5), (24, 23), (37, 16.5)],
      [(24, 23), (24, 38)],
      [(17.5, 11.5), (30.5, 18)],
    ]),
    2.8,
    pen.spark,
  );

void _bill(_Pen pen) => pen
  ..shape([(11, 6), (37, 6), (37, 41), (32.6, 37), (28.3, 41), (24, 37), (19.7, 41), (15.4, 37), (11, 41)], 3)
  ..line(
    Path()
      ..moveTo(30, 14)
      ..arcToPoint(const Offset(30, 27), radius: const Radius.circular(7.5), largeArc: true, clockwise: false)
      ..moveTo(15.5, 18.7)
      ..lineTo(26, 18.7)
      ..moveTo(15.5, 23)
      ..lineTo(25, 23),
    2.8,
    pen.spark,
  );

void _cloud(_Pen pen) => pen
  ..dot(14.5, 22, 9)
  ..dot(26, 16.5, 11.5)
  ..dot(35.5, 23, 7.5)
  ..box(14, 21, 22, 10, 4)
  ..line(
    _strokes([
      [(15.5, 37), (13.5, 42)],
      [(25, 37), (23, 42)],
      [(34.5, 37), (32.5, 42)],
    ]),
    4,
    pen.spark,
  );

// zwei Becher, die Henkel zeigen nach außen
void _mugs(_Pen pen) => pen
  ..line(
    Path()
      ..moveTo(10, 21)
      ..arcToPoint(const Offset(10, 32), radius: const Radius.circular(5.5), clockwise: false)
      ..moveTo(38, 21)
      ..arcToPoint(const Offset(38, 32), radius: const Radius.circular(5.5)),
    3.4,
  )
  ..box(9, 14, 14, 27, 4)
  ..box(25, 14, 14, 27, 4)
  ..box(12.5, 19, 7, 4, 2, pen.spark)
  ..box(28.5, 19, 7, 4, 2, pen.spark);

void _heart(_Pen pen) => pen
  ..fill(
    Path()
      ..moveTo(24, 42)
      ..cubicTo(11, 33, 5, 26, 5, 18)
      ..cubicTo(5, 11.5, 10, 7, 15.5, 7)
      ..cubicTo(19, 7, 22.3, 8.8, 24, 12)
      ..cubicTo(25.7, 8.8, 29, 7, 32.5, 7)
      ..cubicTo(38, 7, 43, 11.5, 43, 18)
      ..cubicTo(43, 26, 37, 33, 24, 42)
      ..close(),
  )
  ..line(
    _strokes([
      [(11.5, 22.5), (18, 22.5), (21.5, 16.5), (26, 28.5), (29, 22.5), (36.5, 22.5)],
    ]),
    3.4,
    pen.spark,
  );

void _bolt(_Pen pen) => pen
  ..shape([(27, 6), (12, 27), (22, 27), (19.5, 42), (36, 20.5), (26, 20.5)], 3.5)
  ..line(
    _strokes([
      [(38, 32), (41, 35)],
      [(9, 12), (12, 15)],
    ]),
    4,
    pen.spark,
  );

void _music(_Pen pen) => pen
  ..line(
    _strokes([
      [(18.5, 36), (18.5, 11), (39, 7), (39, 31)],
    ]),
    4.6,
  )
  ..dot(13, 36.5, 6.5)
  ..dot(33.5, 31.5, 6.5)
  ..line(
    _strokes([
      [(24, 15.5), (33.5, 13.6)],
    ]),
    3.2,
    pen.spark,
  );

void _gift(_Pen pen) => pen
  ..line(
    Path()
      ..moveTo(24, 14)
      ..cubicTo(20, 3, 10, 4, 12.5, 11)
      ..moveTo(24, 14)
      ..cubicTo(28, 3, 38, 4, 35.5, 11),
    3.8,
  )
  ..box(8, 20, 32, 23, 5)
  ..box(5, 12, 38, 11, 3.5)
  ..box(21.8, 12, 4.4, 31, 0, pen.spark);

// Glas mit Deckel, darin eine Münze
void _jar(_Pen pen) => pen
  ..box(12, 4.5, 24, 7, 2.6)
  ..box(9, 14, 30, 29.5, 8)
  ..dot(24, 29, 8.4, pen.spark);

// Nachttischlampe, der helle Ton ist das Licht im Schirm
void _lamp(_Pen pen) => pen
  ..shape([(17.5, 7), (30.5, 7), (38, 24), (10, 24)], 3)
  ..shape([(20, 12.5), (28, 12.5), (31.5, 19.5), (16.5, 19.5)], 2, pen.spark)
  ..box(21.7, 24, 4.6, 14, 0)
  ..box(12.5, 36.5, 23, 6.5, 3);

// Bild am Nagel, darin Uhr und eine Zeile
void _wall(_Pen pen) => pen
  ..line(
    _strokes([
      [(13, 16), (24, 6.5), (35, 16)],
    ]),
    3.4,
  )
  ..box(4.5, 14.5, 39, 28, 5.5)
  ..box(11, 21, 15, 7.5, 2, pen.spark)
  ..line(
    _strokes([
      [(12.5, 35), (35.5, 35)],
    ]),
    3.4,
    pen.spark,
  );

void _screen(_Pen pen) => pen
  ..box(4.5, 8, 39, 26.5, 5.5)
  ..line(
    _strokes([
      [(16, 41), (32, 41)],
    ]),
    4.2,
  )
  ..shape([(20.5, 16), (20.5, 26.5), (29.5, 21.25)], 2.6, pen.spark);

void _films(_Pen pen) => pen
  ..box(5, 21, 38, 22, 5)
  ..shape([(7, 13), (38, 5.5), (39.7, 12.3), (8.7, 19.8)], 4)
  ..line(
    _strokes([
      [(14, 11.8), (18, 17)],
      [(22, 9.9), (26, 15.1)],
      [(30, 8), (34, 13.2)],
    ]),
    3,
    pen.spark,
  )
  ..line(
    _strokes([
      [(13, 32), (28, 32)],
    ]),
    3,
    pen.spark,
  );

void _bulb(_Pen pen) => pen
  ..dot(24, 19, 14.5)
  ..shape([(18, 30), (30, 30), (29, 35), (19, 35)], 3)
  ..line(
    _strokes([
      [(20, 41.5), (28, 41.5)],
    ]),
    4,
  )
  ..line(
    _strokes([
      [(18, 17), (21.5, 23), (24, 18), (26.5, 23), (30, 17)],
    ]),
    3,
    pen.spark,
  );

void _lantern(_Pen pen) => pen
  ..line(
    Path()
      ..moveTo(17.5, 12)
      ..arcToPoint(const Offset(30.5, 12), radius: const Radius.circular(6.5)),
    3.6,
  )
  ..shape([(16.5, 12.5), (31.5, 12.5), (34.5, 17), (13.5, 17)], 3)
  ..box(14, 16, 20, 22, 2.5)
  ..box(18.2, 20.5, 11.6, 14.5, 2, pen.spark)
  ..box(11, 37, 26, 6, 2.5);

void _bench(_Pen pen) => pen
  ..line(
    _strokes([
      [(10, 10), (10, 41)],
      [(38, 10), (38, 41)],
    ]),
    4.6,
  )
  ..box(4, 10, 40, 5.6, 2.4)
  ..box(4, 18, 40, 5.6, 2.4)
  ..box(4, 27, 40, 6.4, 2.8, pen.spark);

void _armchair(_Pen pen) => pen
  ..line(
    _strokes([
      [(40, 14), (40, 42.5)],
      [(36.5, 42.5), (43.5, 42.5)],
      [(9.5, 38), (9.5, 42.5)],
      [(27.5, 38), (27.5, 42.5)],
    ]),
    3.4,
  )
  ..box(8, 14, 21, 20, 6)
  ..box(4, 24, 8.5, 15.5, 4)
  ..box(24.5, 24, 8.5, 15.5, 4)
  ..box(9, 32, 19, 7.5, 2)
  ..box(13.6, 25.5, 9.8, 5.6, 2, pen.spark)
  ..shape([(37.6, 6), (42.4, 6), (44.8, 14), (35.2, 14)], 2, pen.spark);

void _logs(_Pen pen) {
  for (final (x, y) in const [(24.0, 14.5), (14.2, 32.0), (33.8, 32.0)]) {
    pen
      ..dot(x, y, 9.2)
      ..dot(x, y, 4.4, pen.spark);
  }
}

void _stove(_Pen pen) => pen
  ..box(27, 4, 7, 14, 1.5)
  ..box(7, 15, 34, 6, 2.5)
  ..box(10, 18, 28, 22, 3.5)
  ..box(15.5, 24.5, 17, 10, 2.5, pen.spark)
  ..line(
    _strokes([
      [(14, 40), (14, 43)],
      [(34, 40), (34, 43)],
    ]),
    4,
  );

void _lens(_Pen pen) => pen
  ..line(
    _strokes([
      [(31, 31), (40, 40)],
    ]),
    6.4,
  )
  ..dot(20.5, 20.5, 15)
  ..dot(20.5, 20.5, 9.4, pen.spark);

void _car(_Pen pen) => pen
  ..shape([(14, 21), (18, 9.5), (30, 9.5), (34, 21)], 4)
  ..box(6, 19, 36, 17, 5.5)
  ..box(9, 32, 7.5, 10, 2.8)
  ..box(31.5, 32, 7.5, 10, 2.8)
  ..shape([(18.5, 18.5), (20.5, 13), (27.5, 13), (29.5, 18.5)], 1.5, pen.spark)
  ..dot(13.5, 27, 2.7, pen.spark)
  ..dot(34.5, 27, 2.7, pen.spark);

void _tag(_Pen pen) => pen
  ..tilt(-45, () {
    pen
      ..shape([(6, 24), (15, 14), (42, 14), (42, 34), (15, 34)], 5)
      ..dot(14.5, 24, 3.6, pen.spark)
      ..line(
        _strokes([
          [(27, 19), (27, 29)],
          [(35, 19), (35, 29)],
        ]),
        4.2,
        pen.spark,
      );
  });

void _plaster(_Pen pen) => pen.tilt(
  -40,
  () => pen
    ..box(1.5, 15.5, 45, 17, 8.5)
    ..box(16, 15.5, 16, 17, 2, pen.spark),
);

// Gehäuse mit Zählwerk, darunter die Drehscheibe
void _meter(_Pen pen) => pen
  ..box(7, 3, 34, 37, 8)
  ..box(13, 38, 6, 7, 1.5)
  ..box(29, 38, 6, 7, 1.5)
  ..box(12.5, 9, 23, 8, 2.5, pen.spark)
  ..dot(24, 28, 7.5, pen.spark)
  ..line(
    _strokes([
      [(24, 28), (27, 24.5)],
    ]),
    3.5,
  );

void _sky(_Pen pen) => pen
  ..fill(
    Path()
      ..moveTo(3.5, 33)
      ..lineTo(3.5, 28)
      ..arcToPoint(const Offset(44.5, 28), radius: const Radius.circular(20.5))
      ..lineTo(44.5, 33)
      ..close(),
  )
  ..line(
    _strokes([
      [(5.5, 39.5), (42.5, 39.5)],
    ]),
    4,
  )
  ..fill(
    Path()
      ..moveTo(25, 12)
      ..arcToPoint(const Offset(33, 25), radius: const Radius.circular(9), largeArc: true, clockwise: false)
      ..arcToPoint(const Offset(25, 12), radius: const Radius.circular(8.4))
      ..close(),
    pen.spark,
  );
