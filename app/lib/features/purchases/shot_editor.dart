import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../data/receipt_photos.dart';
import '../../src/rust/api/photo.dart';
import '../../theme.dart';
import '../shell/suggestions.dart';

// so hoch wird ein Balken von selbst, mehr als eine gedruckte Zeile
const _line = 0.04;
const _step = 0.01;
const _cutStep = 0.02;
// so viel vom Foto bleibt immer stehen
const _least = 0.1;
const _black = Color(0xFF000000);
const _unshown = 'Das Foto lässt sich nicht anzeigen.';

enum _Part { top, bottom, bar }

ReceiptShot _cut(ReceiptShot s, {double? top, double? bottom, List<Bar>? bars}) =>
    (id: s.id, top: top ?? s.top, bottom: bottom ?? s.bottom, bars: bars ?? s.bars, fits: false);

// ein Foto zum Schneiden und Schwärzen; zu sehen ist genau, was verschickt wird
class ShotEditor extends StatefulWidget {
  const ShotEditor({
    super.key,
    required this.file,
    required this.name,
    required this.shot,
    required this.locked,
    required this.onChanged,
    required this.onDrop,
    this.fitChip = true,
    this.leaveOut = false,
    this.onLarge,
  });

  final File file;
  final String name;
  final ReceiptShot shot;
  final bool locked;
  final ValueChanged<ReceiptShot> onChanged;
  final VoidCallback onDrop;
  // ob es „Passt“ gibt
  final bool fitChip;
  // „Weglassen“ statt „Foto löschen“
  final bool leaveOut;
  // null zeigt groß, was vom Bon rausgeht
  final VoidCallback? onLarge;

  @override
  State<ShotEditor> createState() => _ShotEditorState();
}

class _ShotEditorState extends State<ShotEditor> {
  _Part? _part;
  int _bar = 0;
  // unter dem Finger, gespeichert wird erst beim Loslassen
  ReceiptShot? _moving;
  double _from = 0;
  // „Passt“ gibt es erst, wenn das Foto zu sehen ist
  bool _shown = false;

  ReceiptShot get _shot => _moving ?? widget.shot;

  void _change(ReceiptShot shot) => widget.onChanged(shot);

  void _release() {
    final moved = _moving;
    if (moved == null) return;
    setState(() => _moving = null);
    _change(moved);
  }

  void _swipeFrom(double at) => setState(() {
    _from = at;
    _part = _Part.bar;
    _bar = widget.shot.bars.length;
    _swipeTo(at);
  });

  void _swipeTo(double at) => _moving = _cut(
    widget.shot,
    bars: [
      ...widget.shot.bars,
      Bar(from: math.max(0, math.min(_from, at) - _line / 2), to: math.min(1, math.max(_from, at) + _line / 2)),
    ],
  );

  ReceiptShot _trimmed(_Part end, double by) {
    final s = _shot;
    return end == _Part.top
        ? _cut(s, top: (s.top + by).clamp(0, 1 - _least - s.bottom))
        : _cut(s, bottom: (s.bottom + by).clamp(0, 1 - _least - s.top));
  }

  void _select(double at, double reach) {
    final bars = widget.shot.bars;
    double away(Bar b) => at < b.from ? b.from - at : math.max(0, at - b.to);
    final near = [
      for (final (i, b) in bars.indexed)
        if (away(b) <= reach) i,
    ]..sort((a, b) => away(bars[a]).compareTo(away(bars[b])));
    setState(() {
      _part = near.isEmpty ? null : _Part.bar;
      _bar = near.firstOrNull ?? 0;
    });
  }

  void _add() {
    final s = widget.shot;
    final mid = (s.top + 1 - s.bottom) / 2;
    setState(() {
      _part = _Part.bar;
      _bar = s.bars.length;
    });
    _change(
      _cut(
        s,
        bars: [
          ...s.bars,
          Bar(from: mid - _line / 2, to: mid + _line / 2),
        ],
      ),
    );
  }

  // beide Kanten einzeln: verschieben, dicker und dünner sind dasselbe mit anderen Vorzeichen
  void _shift(double from, double to) {
    final bars = [...widget.shot.bars];
    final was = bars[_bar];
    final next = Bar(from: math.max(0, was.from + from), to: math.min(1, was.to + to));
    if (next.to - next.from < _step) return;
    // am Rand würde ein verschobener Balken sonst dünner
    if (from == to && (was.from + from < 0 || was.to + to > 1)) return;
    bars[_bar] = next;
    _change(_cut(widget.shot, bars: bars));
  }

  void _removeBar() {
    final bars = [...widget.shot.bars];
    final at = _bar;
    final gone = bars.removeAt(at);
    setState(() => _part = null);
    _change(_cut(widget.shot, bars: bars));
    snack(
      context,
      'Balken weg.',
      undo: () {
        if (!mounted || widget.locked) return;
        final now = widget.shot.bars;
        _change(_cut(widget.shot, bars: [...now]..insert(math.min(at, now.length), gone)));
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final icon = iconSize(context);
    final name = widget.name;
    OutlinedButton button(IconData mark, String word, VoidCallback onPressed, {String? spoken}) => OutlinedButton.icon(
      onPressed: widget.locked ? null : onPressed,
      icon: Icon(mark, size: icon),
      label: Text(word, semanticsLabel: spoken),
    );
    final part = _part;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _picture(context),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_shown && widget.fitChip) ...[
                IgnorePointer(
                  ignoring: widget.locked,
                  child: PickChip(
                    'Passt',
                    mark: Icons.check_rounded,
                    spoken: '$name passt',
                    selected: widget.shot.fits,
                    onSelected: (on) {
                      final s = widget.shot;
                      _change((id: s.id, top: s.top, bottom: s.bottom, bars: s.bars, fits: on));
                    },
                  ),
                ),
                const SizedBox(height: 16),
              ],
              if (part != null && !(part == _Part.bar && _bar >= widget.shot.bars.length)) ...[
                Text(switch (part) {
                  _Part.top => 'Schnitt oben',
                  _Part.bottom => 'Schnitt unten',
                  _Part.bar => 'Balken ${_bar + 1}',
                }, style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: part == _Part.bar
                      ? [
                          button(Icons.arrow_upward_rounded, 'Höher', () => _shift(-_step, -_step)),
                          button(Icons.arrow_downward_rounded, 'Tiefer', () => _shift(_step, _step)),
                          button(Icons.add_rounded, 'Dicker', () => _shift(-_step / 2, _step / 2)),
                          button(Icons.remove_rounded, 'Dünner', () => _shift(_step / 2, -_step / 2)),
                          button(Icons.close_rounded, 'Balken weg', _removeBar),
                        ]
                      : [
                          button(Icons.add_rounded, 'Mehr weg', () => _change(_trimmed(part, _cutStep))),
                          button(Icons.remove_rounded, 'Weniger weg', () => _change(_trimmed(part, -_cutStep))),
                        ],
                ),
                const SizedBox(height: 16),
              ],
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (_shown) ...[
                    button(Icons.add_rounded, 'Balken', _add, spoken: 'Balken hinzufügen, $name'),
                    button(
                      Icons.zoom_in_rounded,
                      'Groß ansehen',
                      widget.onLarge ?? () => openShot(context, sentPhoto(widget.file, widget.shot)),
                      spoken: '$name groß ansehen',
                    ),
                  ],
                  TextButton.icon(
                    onPressed: widget.locked ? null : widget.onDrop,
                    icon: Icon(widget.leaveOut ? Icons.close_rounded : Icons.delete_outline_rounded, size: icon),
                    label: widget.leaveOut
                        ? Text('Weglassen', semanticsLabel: '$name weglassen')
                        : Text('Foto löschen', semanticsLabel: '$name löschen'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _picture(BuildContext context) => LayoutBuilder(
    builder: (context, room) => Stack(
      children: [
        Image.file(
          widget.file,
          width: room.maxWidth,
          fit: BoxFit.fitWidth,
          cacheWidth: (room.maxWidth * MediaQuery.devicePixelRatioOf(context)).round(),
          semanticLabel: widget.name,
          frameBuilder: _framed,
          errorBuilder: (_, _, _) => const Padding(
            padding: EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            child: Text('Dieses Foto lässt sich nicht anzeigen. Lösch es und mach ein neues.'),
          ),
        ),
        if (_shown)
          Positioned.fill(
            child: IgnorePointer(
              ignoring: widget.locked,
              child: LayoutBuilder(builder: (context, room) => _marks(context, room.maxHeight)),
            ),
          ),
      ],
    ),
  );

  Widget _framed(BuildContext context, Widget photo, int? frame, bool _) {
    if (frame == null) {
      final p = Palette.of(context);
      return AspectRatio(
        aspectRatio: 3 / 4,
        child: ColoredBox(
          color: p.chip,
          child: Center(
            child: Text('Foto lädt …', style: Theme.of(context).textTheme.bodyLarge!.copyWith(color: p.inkSoft)),
          ),
        ),
      );
    }
    if (!_shown) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _shown = true);
      });
    }
    return photo;
  }

  Widget _marks(BuildContext context, double height) {
    final p = Palette.of(context);
    final s = _shot;
    final gone = p.ground.withValues(alpha: 0.88);
    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            excludeFromSemantics: true,
            onHorizontalDragStart: (d) => _swipeFrom(d.localPosition.dy / height),
            onHorizontalDragUpdate: (d) => setState(() => _swipeTo(d.localPosition.dy / height)),
            onHorizontalDragEnd: (_) => _release(),
            onHorizontalDragCancel: () => setState(() => _moving = null),
            onTapUp: (d) => _select(d.localPosition.dy / height, 24 / height),
            child: Stack(
              children: [
                for (final (i, b) in s.bars.indexed)
                  Positioned(
                    top: b.from * height,
                    height: (b.to - b.from) * height,
                    left: 0,
                    right: 0,
                    child: Semantics(
                      container: true,
                      button: true,
                      label: 'Balken ${i + 1}, ${widget.name}',
                      onTap: () => setState(() {
                        _part = _Part.bar;
                        _bar = i;
                      }),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: _black,
                          border: _part == _Part.bar && _bar == i ? Border.all(color: apricot, width: 2) : null,
                        ),
                      ),
                    ),
                  ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  height: s.top * height,
                  child: ColoredBox(color: gone),
                ),
                Positioned(
                  bottom: 0,
                  left: 0,
                  right: 0,
                  height: s.bottom * height,
                  child: ColoredBox(color: gone),
                ),
              ],
            ),
          ),
        ),
        _handle(context, _Part.top, height),
        _handle(context, _Part.bottom, height),
      ],
    );
  }

  Widget _handle(BuildContext context, _Part end, double height) {
    final p = Palette.of(context);
    final up = end == _Part.top;
    final cut = up ? _shot.top : _shot.bottom;
    String percent(double part) => '${(part * 100).round()} Prozent';
    final word = up ? 'Oben' : 'Unten';
    return Positioned(
      top: up ? cut * height : null,
      bottom: up ? null : cut * height,
      right: 8,
      child: Semantics(
        container: true,
        slider: true,
        excludeSemantics: true,
        label: '$word abschneiden, ${widget.name}',
        value: percent(cut),
        increasedValue: percent(cut + _cutStep),
        decreasedValue: percent(math.max(0, cut - _cutStep)),
        onIncrease: () => _change(_trimmed(end, _cutStep)),
        onDecrease: () => _change(_trimmed(end, -_cutStep)),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => _part = end),
          onVerticalDragStart: (_) => setState(() => _part = end),
          onVerticalDragUpdate: (d) =>
              setState(() => _moving = _trimmed(end, (up ? d.primaryDelta! : -d.primaryDelta!) / height)),
          onVerticalDragEnd: (_) => _release(),
          onVerticalDragCancel: () => setState(() => _moving = null),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
            child: Align(
              alignment: up ? Alignment.topRight : Alignment.bottomRight,
              widthFactor: 1,
              heightFactor: 1,
              child: DecoratedBox(
                decoration: ShapeDecoration(color: p.pill, shape: const StadiumBorder()),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.height_rounded, size: iconSize(context), color: p.onPill),
                      const SizedBox(width: 6),
                      Text(word, style: Theme.of(context).textTheme.titleSmall!.copyWith(color: p.onPill)),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// genau das Bild, das an den Server geht
Future<Uint8List> sentPhoto(File file, ReceiptShot s) async =>
    receiptPhoto(jpeg: await file.readAsBytes(), top: s.top, bottom: s.bottom, bars: s.bars);

Future<void> openShot(BuildContext context, Future<Uint8List> photo) =>
    openShots(context, photo.then((jpeg) => [jpeg]), title: 'Foto vom Bon');

// mehrere sind die Stücke eines langen Bilds
Future<void> openShots(BuildContext context, Future<List<Uint8List>> photos, {required String title}) => Navigator.push(
  context,
  MaterialPageRoute<void>(
    builder: (_) => Scaffold(
      appBar: AppBar(title: Text(title)),
      body: SafeArea(
        child: InteractiveViewer(
          maxScale: 8,
          child: Center(
            child: FutureBuilder(
              future: photos,
              builder: (_, read) => switch (read) {
                AsyncSnapshot(data: [final jpeg]) => Image.memory(
                  jpeg,
                  semanticLabel: title,
                  errorBuilder: (_, _, _) => const Text(_unshown),
                ),
                AsyncSnapshot(data: final jpegs?) => FittedBox(
                  child: Column(
                    spacing: 24,
                    children: [
                      for (final (i, jpeg) in jpegs.indexed)
                        Image.memory(
                          jpeg,
                          semanticLabel: '$title, Stück ${i + 1}',
                          errorBuilder: (_, _, _) => const Text(_unshown),
                        ),
                    ],
                  ),
                ),
                AsyncSnapshot(hasError: true) => const Text(_unshown),
                _ => const Text('Foto lädt …'),
              },
            ),
          ),
        ),
      ),
    ),
  ),
);
