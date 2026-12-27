import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../symbols.dart';
import '../../theme.dart';

enum Section {
  today('Heute', Sym.today),
  tasks('Aufgaben', Sym.tasks),
  food('Essen', Sym.cutlery),
  wake('Wecker', Sym.wake),
  more('Mehr', Sym.more);

  const Section(this.word, this.sym);

  final String word;
  final Sym sym;
}

// so viel Luft bleibt mindestens zwischen zwei Wörtern
const _air = 8.0;

// nicht NavigationBar: die deckelt die Schrift bei 130 % und animiert jeden Wechsel
class SectionBar extends StatelessWidget {
  const SectionBar({super.key, required this.at, required this.onTap, this.sections = Section.values});

  final Section at;
  final ValueChanged<Section> onTap;
  final List<Section> sections;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Material(
      color: p.ground,
      shape: Border(top: BorderSide(color: p.line)),
      child: SafeArea(
        top: false,
        left: false,
        right: false,
        minimum: const EdgeInsets.only(bottom: 6),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6) + sideInset(context),
          child: LayoutBuilder(builder: (context, box) => _words(context, box.maxWidth)),
        ),
      ),
    );
  }

  // ein Schrumpffaktor für alle, sonst stünde „Aufgaben“ kleiner da als „Mehr“
  Widget _words(BuildContext context, double width) {
    final style = Theme.of(context).textTheme.labelSmall!
        .copyWith(fontSize: MediaQuery.textScalerOf(context).scale(12), fontWeight: FontWeight.w700, height: 1.25);
    // fett gemessen, damit sich beim Wechsel nichts verschiebt
    final widths = [for (final s in sections) _width(s.word, style)];
    final sum = widths.reduce((a, b) => a + b);
    final shrink = math.min(1.0, (width - widths.length * _air) / sum);
    final rest = (width - sum * shrink) / widths.length;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (i, s) in sections.indexed)
          SizedBox(
            width: widths[i] * shrink + rest,
            child: _Point(
              section: s,
              place: 'Punkt ${i + 1} von ${sections.length}',
              on: s == at,
              style: style.copyWith(fontSize: style.fontSize! * shrink),
              onTap: () => onTap(s),
            ),
          ),
      ],
    );
  }

  double _width(String word, TextStyle style) {
    final text = TextPainter(
      text: TextSpan(text: word, style: style),
      textDirection: TextDirection.ltr,
    )..layout();
    final width = text.width;
    text.dispose();
    return width;
  }
}

class _Point extends StatelessWidget {
  const _Point({
    required this.section,
    required this.place,
    required this.on,
    required this.style,
    required this.onTap,
  });

  final Section section;
  final String place;
  final bool on;
  final TextStyle style;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final color = on ? p.ink : p.inkSoft;
    return Semantics(
      container: true,
      button: true,
      selected: on,
      label: '${section.word}, $place',
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: const BorderRadius.all(Radius.circular(16)),
        child: Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 56,
                height: 32,
                alignment: Alignment.center,
                decoration: ShapeDecoration(color: on ? p.chip : null, shape: const StadiumBorder()),
                child: Symbol(section.sym, size: 22, ink: color, spark: on ? p.chip : p.ground),
              ),
              const SizedBox(height: 3),
              Text(
                section.word,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.visible,
                textScaler: TextScaler.noScaling,
                style: style.copyWith(color: color, fontWeight: on ? FontWeight.w700 : FontWeight.w600),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
