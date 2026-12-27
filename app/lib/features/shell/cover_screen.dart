import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../src/rust/api/photo.dart';
import '../../theme.dart';
import 'suggestions.dart';

// Spalte und Zeile, ab 0 von oben links
typedef Boxes = Set<(int, int)>;

const _black = Color(0xFF000000);
const _ninths = [
  'Oben links', 'Oben Mitte', 'Oben rechts', //
  'Mitte links', 'Mitte', 'Mitte rechts',
  'Unten links', 'Unten Mitte', 'Unten rechts',
];

// das Foto zum Übermalen; null heißt zurück, dann bleibt es, wie es war
Future<Boxes?> openCover(BuildContext context, Uint8List jpeg, {required String name, Boxes black = const {}}) =>
    Navigator.push<Boxes>(
      context,
      MaterialPageRoute(
        builder: (_) => CoverScreen(jpeg: jpeg, name: name, black: black),
      ),
    );

class CoverScreen extends StatefulWidget {
  const CoverScreen({super.key, required this.jpeg, required this.name, this.black = const {}});

  final Uint8List jpeg;
  final String name;
  final Boxes black;

  @override
  State<CoverScreen> createState() => _CoverScreenState();
}

class _CoverScreenState extends State<CoverScreen> {
  ui.Image? _pic;
  bool _broken = false;
  late (int, int) _grid;
  // je Wisch eine Menge, so nimmt „Letztes zurück“ genau einen zurück
  late final List<Boxes> _strokes = [if (widget.black.isNotEmpty) widget.black];
  Offset? _finger;

  Boxes get _covered => {for (final s in _strokes) ...s};

  @override
  void initState() {
    super.initState();
    _decode();
  }

  @override
  void dispose() {
    _pic?.dispose();
    super.dispose();
  }

  Future<void> _decode() async {
    try {
      final codec = await ui.instantiateImageCodec(widget.jpeg);
      final pic = (await codec.getNextFrame()).image;
      codec.dispose();
      if (!mounted) return pic.dispose();
      setState(() {
        _pic = pic;
        _grid = photoGrid(width: pic.width, height: pic.height);
      });
    } catch (_) {
      if (mounted) setState(() => _broken = true);
    }
  }

  // auch die Kästchen zwischen zwei Meldungen, ein schneller Wisch ließe sonst Lücken
  void _paint(Offset to, Size room) {
    final (cols, rows) = _grid;
    final from = _finger ?? to;
    final box = math.min(room.width / cols, room.height / rows);
    final steps = math.max(1, ((to - from).distance / box * 2).ceil());
    setState(() {
      for (var i = 0; i <= steps; i++) {
        final at = Offset.lerp(from, to, i / steps)!;
        if (!room.contains(at)) continue;
        _strokes.last.add((at.dx * cols ~/ room.width, at.dy * rows ~/ room.height));
      }
      _finger = to;
    });
  }

  Boxes _ninth(int n) {
    final (cols, rows) = _grid;
    return {
      for (var col = 0; col < cols; col++)
        for (var row = 0; row < rows; row++)
          if (col * 3 ~/ cols == n % 3 && row * 3 ~/ rows == n ~/ 3) (col, row),
    };
  }

  void _toggle(Boxes part, bool on) => setState(() {
    if (on) return _strokes.add(part);
    for (final (i, s) in _strokes.indexed) {
      _strokes[i] = s.difference(part);
    }
    _strokes.removeWhere((s) => s.isEmpty);
  });

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final icon = iconSize(context);
    final spoken = MediaQuery.accessibleNavigationOf(context);
    final pic = _pic;
    final covered = _covered;
    final most = pic != null && covered.length * 4 >= _grid.$1 * _grid.$2 * 3;
    return Scaffold(
      appBar: AppBar(title: Text('${widget.name} abdecken')),
      body: SafeArea(
        minimum: const EdgeInsets.fromLTRB(20, 4, 20, 16),
        child: Padding(
          padding: sideInset(context),
          child: CustomScrollView(
            slivers: [
              SliverFillRemaining(
                hasScrollBody: false,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      spoken
                          ? 'Wähl die Stellen, die niemand sehen soll. Sie werden schwarz.'
                          : 'Wisch über alles, was niemand sehen soll. Es wird schwarz.',
                      style: type.bodyLarge,
                    ),
                    const SizedBox(height: 12),
                    Expanded(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 280),
                        // im Stack zählt nur minHeight, wie bei der Kamera
                        child: Stack(children: [Positioned.fill(child: _picture(context, covered))]),
                      ),
                    ),
                    const SizedBox(height: 12),
                    if (most)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: Text('Es ist fast nichts mehr zu sehen.', style: type.bodyLarge),
                      ),
                    if (spoken && pic != null) ...[
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final (n, word) in _ninths.indexed)
                            if (_ninth(n) case final part)
                              PickChip(
                                word,
                                mark: covered.containsAll(part) ? Icons.check_rounded : null,
                                spoken: '$word abdecken',
                                selected: covered.containsAll(part),
                                onSelected: (on) => _toggle(part, on),
                              ),
                        ],
                      ),
                      const SizedBox(height: 12),
                    ],
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        OutlinedButton.icon(
                          onPressed: _strokes.isEmpty ? null : () => setState(_strokes.removeLast),
                          icon: Icon(Icons.undo_rounded, size: icon),
                          label: const Text('Letztes zurück'),
                        ),
                        OutlinedButton.icon(
                          onPressed: _strokes.isEmpty ? null : () => setState(_strokes.clear),
                          icon: Icon(Icons.layers_clear_rounded, size: icon),
                          label: const Text('Alles aufdecken'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: pic == null ? null : () => closeRoute(context, covered),
                      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                      icon: Icon(Icons.check_rounded, size: icon),
                      label: const Text('Fertig'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _picture(BuildContext context, Boxes covered) {
    final pic = _pic;
    if (pic == null) {
      return Center(child: Text(_broken ? 'Das Foto lässt sich nicht anzeigen.' : 'Foto lädt …'));
    }
    return Center(
      child: AspectRatio(
        aspectRatio: pic.width / pic.height,
        child: LayoutBuilder(
          builder: (_, box) => RawGestureDetector(
            // gewinnt sofort, sonst rollte die Seite unter dem Finger weg
            gestures: {
              EagerGestureRecognizer: GestureRecognizerFactoryWithHandlers<EagerGestureRecognizer>(
                EagerGestureRecognizer.new,
                (_) {},
              ),
            },
            child: Listener(
              onPointerDown: (e) {
                _finger = null;
                _strokes.add({});
                _paint(e.localPosition, box.biggest);
              },
              onPointerMove: (e) => _paint(e.localPosition, box.biggest),
              child: Semantics(
                image: true,
                label: widget.name,
                child: CustomPaint(painter: _Covered(pic, _grid, covered)),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Covered extends CustomPainter {
  const _Covered(this.pic, this.grid, this.black);

  final ui.Image pic;
  final (int, int) grid;
  final Boxes black;

  @override
  void paint(Canvas canvas, Size size) {
    paintImage(canvas: canvas, rect: Offset.zero & size, image: pic, fit: BoxFit.fill);
    final (cols, rows) = grid;
    final (w, h) = (size.width / cols, size.height / rows);
    // ohne Kantenglättung, sonst schimmert zwischen zwei Kästchen das Foto durch
    final ink = Paint()
      ..color = _black
      ..isAntiAlias = false;
    for (final (col, row) in black) {
      canvas.drawRect(Rect.fromLTWH(col * w, row * h, w, h), ink);
    }
  }

  @override
  bool shouldRepaint(_Covered old) => true;
}
