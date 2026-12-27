import 'package:material_ui/material_ui.dart';

import '../../src/rust/api/pulse.dart';
import '../../theme.dart';
import '../history/charts.dart' show PulseChart;
import '../shell/section_card.dart';
import '../tasks/labels.dart' show clock;
import '../trips/trips.dart' show clockOf;
import 'labels.dart';

// yesterday: heute reicht es noch nicht, line ist dann die von gestern
typedef TodayBeat = ({PulseGlance glance, bool yesterday, List<int?> line, int dayStart});

class TodayCard extends StatelessWidget {
  const TodayCard(this.beat, {super.key, required this.numbers, this.missing});

  final TodayBeat beat;
  final bool numbers;
  // das Recht fehlt inzwischen, darunter steht, wie es wiederkommt
  final Widget? missing;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final small = type.bodySmall!.copyWith(color: Palette.of(context).inkSoft);
    final (:glance, :yesterday, :line, :dayStart) = beat;
    final PulseGlance(:awake, :asleep, :arrived, :untilMs) = glance;
    final waiting = 'Von heute ist noch ${arrived ? 'wenig' : 'nichts'} da, das kommt von allein.';
    final said = [
      if (numbers && awake != null) 'Heute am Tag etwa\u00a0$awake.',
      if (awake == null && !yesterday) littleNow,
      if (yesterday) waiting,
      if (numbers && yesterday) 'Gestern am Tag etwa\u00a0${glance.yesterday}.',
      if (numbers && asleep != null) 'Letzte Nacht im Schlaf etwa\u00a0$asleep.',
    ];
    final stand = [
      if (numbers && (awake ?? asleep ?? glance.yesterday) != null) 'Schläge in der Minute.',
      if (yesterday)
        'Gestern'
      else if (awake != null && untilMs != null)
        'Stand ${clockOf(DateTime.fromMillisecondsSinceEpoch(untilMs))}',
    ];
    return SectionCard(
      heading: beatHeading,
      children: [
        if (said.isNotEmpty)
          Text(
            said.join(roomForSymbol(context) ? ' ' : '\n'),
            style: type.titleMedium!.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
          ),
        if (stand.isNotEmpty) Text(stand.join(' '), style: small),
        if (line.nonNulls.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: PulseChart(awake: line, ends: (clock(dayStart), clock(dayStart))),
          ),
        ?missing,
      ],
    );
  }
}
