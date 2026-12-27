import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../symbols.dart';
import '../../theme.dart';

class Cover extends StatelessWidget {
  const Cover(this.color, {super.key, this.size = 52, this.child});

  final Color color;
  final double size;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: color, borderRadius: size < 40 ? BorderRadius.circular(6) : coverRadius),
      child: child,
    );
  }
}

class AreaCover extends StatelessWidget {
  const AreaCover(this.area, {super.key, this.size = 52, this.sym});

  final Area area;
  final double size;

  // statt des Bereichssymbols
  final Sym? sym;

  @override
  Widget build(BuildContext context) {
    return Cover(
      areaColors[area]!,
      size: size,
      child: Center(
        child: Symbol(sym ?? areaSyms[area]!, size: (size * 0.6).roundToDouble(), ink: onCover, spark: Colors.white),
      ),
    );
  }
}

class AreaDot extends StatelessWidget {
  const AreaDot(this.color, {super.key});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 10,
      height: 10,
      decoration: BoxDecoration(color: color, borderRadius: const BorderRadius.all(Radius.circular(3))),
    );
  }
}

class TrackRow extends StatelessWidget {
  const TrackRow({
    super.key,
    required this.area,
    required this.title,
    required this.meta,
    this.metaLines = 3,
    this.sym,
    this.cover = true,
    this.titleColor,
    this.struck = false,
    this.under,
    this.trailing,
    this.onTap,
  });

  final Area area;
  final String title;
  final String meta;
  final int metaLines;
  final Sym? sym;
  final bool cover;
  final Color? titleColor;
  final bool struck;
  // ein Knopf unter dem Titel, seine Tippfläche ist zugleich der Abstand zur nächsten Zeile
  final Widget? under;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;

    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 70),
        child: Padding(
          padding: EdgeInsets.fromLTRB(20, under == null ? 9 : 0, trailing == null ? 20 : 8, under == null ? 9 : 0),
          child: Row(
            crossAxisAlignment: under == null ? CrossAxisAlignment.center : CrossAxisAlignment.start,
            children: [
              if (cover) ...[AreaCover(area, sym: sym), const SizedBox(width: 14)],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: type.titleMedium!.copyWith(
                        color: titleColor,
                        decoration: struck ? TextDecoration.lineThrough : null,
                        decorationColor: p.inkSoft,
                      ),
                    ),
                    if (meta.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        meta,
                        maxLines: metaLines,
                        overflow: TextOverflow.ellipsis,
                        style: type.bodySmall!.copyWith(color: p.inkSoft),
                      ),
                    ],
                    ?under,
                  ],
                ),
              ),
              ?trailing,
            ],
          ),
        ),
      ),
    );
  }
}

// nach dem Neuladen steht am selben Haken schon das Gegenteil, ein schneller zweiter Tipp träfe das
class TapPause {
  TapPause({this.across = Duration.zero, this.elapsed});

  // rücken Zeilen nach, gilt eine kurze Sperre auch für die anderen
  final Duration across;
  final Duration Function()? elapsed;
  // nicht die Uhrzeit: wird sie zurückgestellt, bliebe jeder Haken gesperrt
  final _watch = Stopwatch()..start();
  final _last = <String, Duration>{};
  Duration? _any;

  bool blocks(String id, [Duration pause = const Duration(seconds: 1)]) {
    final now = elapsed?.call() ?? _watch.elapsed;
    if (_last[id] case final last? when now - last < pause) return true;
    if (_any case final any? when now - any < across) return true;
    _last[id] = _any = now;
    return false;
  }

  // nach einem Schreibfehler
  void free(String id) {
    _last.remove(id);
    _any = null;
  }
}

class CheckRing extends StatelessWidget {
  const CheckRing({super.key, required this.done, required this.label, required this.onTap});

  final bool done;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Semantics(
      container: true,
      button: true,
      checked: done,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      child: InkResponse(
        onTap: onTap,
        radius: 24,
        child: SizedBox.square(
          dimension: 48,
          child: Center(
            child: AnimatedContainer(
              duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 160),
              curve: easeOutStrong,
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: done ? p.ink : p.ground,
                border: Border.all(color: done ? p.ink : p.ring, width: 2),
              ),
              child: done ? Icon(Icons.check_rounded, size: 18, color: p.ground) : null,
            ),
          ),
        ),
      ),
    );
  }
}
