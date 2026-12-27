import 'package:material_ui/material_ui.dart';

import '../../theme.dart';

class CountStepper extends StatelessWidget {
  const CountStepper({
    super.key,
    required this.label,
    required this.count,
    required this.min,
    required this.max,
    required this.text,
    required this.lessTip,
    required this.moreTip,
    required this.onChanged,
    this.start,
    this.startLess,
    this.emptyText,
  });

  final String label;
  // null heißt: noch nichts gewählt, der erste Tipp setzt start
  final int? count;
  final int min;
  final int max;
  final String Function(int) text;
  final String lessTip;
  final String moreTip;
  final ValueChanged<int> onChanged;
  final int? start;
  // Anfang über Minus, etwa 0 für „keins“; ohne Angabe auch start
  final int? startLess;
  final String? emptyText;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final count = this.count;
    final first = start ?? min;
    final less = count == null
        ? () => onChanged(startLess ?? first)
        : count > min
        ? () => onChanged(count - 1)
        : null;
    final more = count == null
        ? () => onChanged(first)
        : count < max
        ? () => onChanged(count + 1)
        : null;
    // auf einer Karte wie die übrigen Knöpfe dort, sonst grau auf grau
    final face = OutlinedButtonTheme.of(context).style?.backgroundColor?.resolve({}) ?? p.chip;
    final round = IconButton.styleFrom(
      backgroundColor: face,
      disabledBackgroundColor: face,
      fixedSize: const Size.square(48),
    );
    final style = Theme.of(context).textTheme.bodyLarge!.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);

    // TalkBack stellt den Wert auch per Wischen hoch und runter, die Knöpfe bleiben einzeln antippbar
    return Semantics(
      container: true,
      label: count == null ? emptyText ?? label : label,
      value: count == null ? null : text(count),
      // ohne Wert verlangt Flutter auch keine Folgewerte
      increasedValue: more == null || count == null ? null : text(count + 1),
      decreasedValue: less == null || count == null ? null : text(count - 1),
      onIncrease: more,
      onDecrease: less,
      child: Row(
        children: [
          IconButton(tooltip: lessTip, onPressed: less, style: round, icon: const Icon(Icons.remove_rounded)),
          Flexible(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: ExcludeSemantics(
                // so breit wie der längste Wert, sonst rutscht „+“ beim nächsten Tipp unter dem Daumen weg
                child: IndexedStack(
                  index: count == null ? max - min + 1 : count - min,
                  alignment: count == null ? Alignment.center : AlignmentDirectional.centerStart,
                  children: [
                    for (var n = min; n <= max; n++) Text(text(n), style: style),
                    // grau, damit der Strich nicht wie ein dritter Minus-Knopf aussieht
                    Text('–', style: style.copyWith(color: p.inkSoft)),
                  ],
                ),
              ),
            ),
          ),
          IconButton(tooltip: moreTip, onPressed: more, style: round, icon: const Icon(Icons.add_rounded)),
        ],
      ),
    );
  }
}

// Stepper mit „Leeren“ daneben, null heißt nichts eingetragen
class ClearableStepper extends StatelessWidget {
  const ClearableStepper({
    super.key,
    required this.label,
    required this.count,
    required this.max,
    required this.start,
    required this.text,
    required this.lessTip,
    required this.moreTip,
    required this.onChanged,
    this.min = 0,
    this.startLess,
  });

  final String label;
  final int? count;
  final int min;
  final int max;
  final int start;
  final int? startLess;
  final String Function(int) text;
  final String lessTip;
  final String moreTip;
  final ValueChanged<int?> onChanged;

  @override
  Widget build(BuildContext context) {
    final stepper = CountStepper(
      label: label,
      count: count,
      min: min,
      max: max,
      start: start,
      startLess: startLess,
      text: text,
      emptyText: '$label, noch nicht eingetragen',
      lessTip: lessTip,
      moreTip: moreTip,
      onChanged: onChanged,
    );
    // ohne Wert nur abgeblendet statt weg, damit der Stepper nicht springt
    final clear = TextButton(
      onPressed: count == null ? null : () => onChanged(null),
      child: Text('Leeren', semanticsLabel: '$label leeren'),
    );
    // in einer Karte bliebe bei großer Schrift neben „Leeren“ kein Platz für den Wert
    if (MediaQuery.textScalerOf(context).scale(10) >= 15) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [stepper, clear]);
    }
    return Row(
      children: [
        Expanded(child: stepper),
        clear,
      ],
    );
  }
}
