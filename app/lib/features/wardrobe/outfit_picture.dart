import 'dart:io';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../../src/rust/api/wardrobe.dart';
import '../../symbols.dart';
import '../../theme.dart';
import 'wardrobe.dart';

class PicturePiece {
  const PicturePiece({required this.id, required this.name, required this.part, this.photo, this.cut});

  final String id;
  final String name;
  final ClothPart part;
  final File? photo;
  // freigestellt, mit durchsichtigem Rand
  final File? cut;
}

const _widest = 360.0;

// das Outfit wie auf dem Bett ausgelegt; die Liste mit den Knöpfen steht beim Aufrufer
class OutfitPicture extends StatelessWidget {
  const OutfitPicture({super.key, required this.pieces, this.onTap});

  final List<PicturePiece> pieces;
  final void Function(String id)? onTap;

  @override
  Widget build(BuildContext context) {
    if (pieces.isEmpty) return const SizedBox.shrink();
    final names = [for (final p in pieces) p.name];
    final last = names.removeLast();
    final laid = _lay(pieces);
    return Semantics(
      container: true,
      image: true,
      label: names.isEmpty ? 'Outfit: $last.' : 'Outfit: ${names.join(', ')} und $last.',
      excludeSemantics: true,
      child: LayoutBuilder(
        builder: (context, box) {
          final wide = min(box.maxWidth, _widest);
          return Center(
            heightFactor: 1,
            child: SizedBox(
              width: wide,
              height: laid.height * wide,
              child: Stack(
                children: [
                  for (final (:piece, :spot, :at) in laid.spots)
                    Positioned(
                      key: ValueKey(piece.id),
                      left: spot.left * wide,
                      top: spot.top * wide,
                      width: spot.width * wide,
                      height: spot.height * wide,
                      child: Align(
                        alignment: at,
                        child: _Piece(piece, spot.size * wide, onTap: onTap),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

typedef _Spot = ({PicturePiece piece, Rect spot, Alignment at});

const _garments = {ClothPart.layer, ClothPart.jacket};

double _room(ClothPart part) => switch (part) {
  ClothPart.shoes => 0.5,
  ClothPart.extra => 0.45,
  _ => 1,
};

// alle Maße als Anteil der Breite; links der Körper, rechts Jacke, Zubehör und unten die Schuhe
({double height, List<_Spot> spots}) _lay(List<PicturePiece> pieces) {
  final rest = [...pieces];
  PicturePiece? take(Set<ClothPart> parts) {
    final found = rest.where((p) => parts.contains(p.part)).firstOrNull;
    rest.remove(found);
    return found;
  }

  final whole = take({ClothPart.whole});
  final lower = whole == null ? take({ClothPart.bottom}) : null;
  // ohne Oberteil rückt der Pullover an dessen Platz
  final upper = whole ?? take({ClothPart.top}) ?? take({ClothPart.layer}) ?? take({ClothPart.jacket});
  final body = [?upper, ?lower];
  if (body.isEmpty) body.add(rest.removeAt(0));

  if (rest.isEmpty && body.length == 1) {
    return (height: 0.8, spots: [(piece: body.single, spot: const Rect.fromLTWH(0.15, 0, 0.7, 0.8), at: .center)]);
  }

  final garments = rest.any((p) => _garments.contains(p.part));
  final rows = <List<PicturePiece>>[
    for (final p in rest)
      if (p.part != ClothPart.shoes && p.part != ClothPart.extra) [p],
  ];
  final extras = [
    for (final p in rest)
      if (p.part == ClothPart.extra) p,
  ];
  // in der breiten Spalte liegt Zubehör zu zweit nebeneinander
  final across = garments ? 2 : 1;
  for (var i = 0; i < extras.length; i += across) {
    rows.add(extras.sublist(i, min(i + across, extras.length)));
  }
  rows.addAll([
    for (final p in rest)
      if (p.part == ClothPart.shoes) [p],
  ]);

  final need = rows.fold(0.0, (sum, row) => sum + _room(row.first.part));
  final tall = max(switch (body) {
    [_, _] => 1.32,
    [final one] when one.part == ClothPart.whole => 1.0,
    _ => 0.85,
  }, need * 0.42);
  final left = rest.isEmpty
      ? 0.2
      : garments
      ? 0.0
      : 0.06;
  final spots = <_Spot>[];

  final unit = min(0.64, tall / max(need, 1));
  final gap = (tall - need * unit) / max(rows.length - 1, 1);
  final from = garments ? 0.48 : 0.64;
  final span = garments ? 0.52 : 0.34;
  // eine einzelne Zeile liegt oben neben dem Oberteil, nur Schuhe liegen unten
  var y = rows.length == 1 ? (rows.single.first.part == ClothPart.shoes ? gap : gap * 0.15) : 0.0;
  for (final row in rows) {
    final high = _room(row.first.part) * unit;
    for (final (i, p) in row.indexed) {
      spots.add((
        piece: p,
        spot: Rect.fromLTWH(from + span / row.length * i, y, span / row.length, high),
        at: !_garments.contains(p.part)
            ? .center
            // kleine Jacken lägen sonst zu weit unter dem Oberteil
            : unit < 0.5
            ? const Alignment(-0.5, 0)
            : .centerLeft,
      ));
    }
    y += high + gap;
  }

  // zuletzt, damit das Oberteil auf der Jacke liegt und nicht darunter
  if (body case [final above, final below]) {
    spots.addAll([
      (piece: below, spot: Rect.fromLTWH(left, tall * 0.44, 0.57, tall * 0.56), at: .topCenter),
      (piece: above, spot: Rect.fromLTWH(left, 0, 0.57, tall * 0.46), at: garments ? .bottomRight : .bottomCenter),
    ]);
  } else {
    spots.add((piece: body.single, spot: Rect.fromLTWH(left, 0, 0.57, tall), at: garments ? .centerRight : .center));
  }
  return (height: tall, spots: spots);
}

class _Piece extends StatelessWidget {
  const _Piece(this.piece, this.room, {required this.onTap});

  final PicturePiece piece;
  final Size room;
  final void Function(String id)? onTap;

  // die kleine Skala macht das Bild rechnerisch größer als den Platz, so füllt auch ein kleines ihn aus
  Image _image(BuildContext context, File file, ImageFrameBuilder frame, Widget instead) => Image.file(
    file,
    scale: 0.1,
    cacheWidth: (room.width * MediaQuery.devicePixelRatioOf(context)).round(),
    frameBuilder: frame,
    errorBuilder: (_, _, _) => instead,
  );

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    Widget shown = SizedBox.square(
      dimension: room.shortestSide,
      child: Center(
        child: Symbol(partSyms[piece.part]!, size: room.shortestSide * 0.6, ink: p.ink, spark: apricot),
      ),
    );
    if (piece.photo case final photo?) {
      shown = _image(
        context,
        photo,
        (_, image, _, _) => DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            border: Border.all(color: p.ring),
            borderRadius: coverRadius,
          ),
          child: ClipRRect(borderRadius: coverRadius, child: image),
        ),
        shown,
      );
    }
    if (piece.cut case final cut?) {
      shown = _image(context, cut, (_, image, _, _) => _Outlined(color: p.ring, child: image), shown);
    }
    if (onTap case final tap?) {
      return GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => tap(piece.id), child: shown);
    }
    return shown;
  }
}

// ein weißes Hemd wäre auf der hellen Karte sonst nicht zu sehen, eine schwarze Hose nicht auf der dunklen
class _Outlined extends StatelessWidget {
  const _Outlined({required this.color, required this.child});

  final Color color;
  final Widget child;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      Positioned.fill(
        child: ColorFiltered(
          colorFilter: ColorFilter.mode(color, BlendMode.srcIn),
          child: Stack(
            fit: StackFit.expand,
            children: [
              for (final to in const [Offset(-1, -1), Offset(1, -1), Offset(-1, 1), Offset(1, 1)])
                Transform.translate(offset: to, child: child),
            ],
          ),
        ),
      ),
      child,
    ],
  );
}
