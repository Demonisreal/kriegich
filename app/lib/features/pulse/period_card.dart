import 'package:material_ui/material_ui.dart';

import '../../src/rust/api/pulse.dart';
import '../../theme.dart';
import '../history/charts.dart' show PulseChart, endName;
import '../shell/section_card.dart';
import 'labels.dart';

class PeriodCard extends StatefulWidget {
  const PeriodCard(this.periods, {super.key, required this.numbers});

  // je Länge in Tagen
  final Map<int, PulsePeriod> periods;
  final bool numbers;

  @override
  State<PeriodCard> createState() => _PeriodCardState();
}

class _PeriodCardState extends State<PeriodCard> {
  late var _days = widget.periods.keys.first;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final period = widget.periods[_days]!;
    final line = period.line;
    final named = endName(context);
    final usual = widget.numbers ? usualText(period) : null;
    final empty = line.every((d) => d.awake == null && d.asleep == null);
    return SectionCard(
      heading: periodHeading,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final days in widget.periods.keys)
              ChoiceChip(
                label: Text('$days Tage'),
                selected: days == _days,
                onSelected: (_) => setState(() => _days = days),
              ),
          ],
        ),
        if (empty)
          Text(nothingInWeek, style: type.bodyLarge)
        else ...[
          if (usual != null)
            Text(usual, style: type.titleMedium!.copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Semantics(
              container: usual == null,
              label: usual == null ? lineSpoken(period, numbers: widget.numbers) : null,
              child: PulseChart(
                awake: [for (final d in line) d.awake],
                asleep: [for (final d in line) d.asleep],
                ends: (named(line.first.day), named(line.last.day)),
              ),
            ),
          ),
          ExcludeSemantics(
            child: Wrap(
              spacing: 16,
              runSpacing: 4,
              children: [_LineName('am Tag', p.ink, 2.5), _LineName('im Schlaf', p.inkSoft, 1.5)],
            ),
          ),
        ],
      ],
    );
  }
}

class _LineName extends StatelessWidget {
  const _LineName(this.name, this.color, this.thick);

  final String name;
  final Color color;
  final double thick;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(width: 16, height: thick, color: color),
      const SizedBox(width: 6),
      Text(name, style: Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft)),
    ],
  );
}
