import 'package:material_ui/material_ui.dart';

import '../../src/rust/api/sleep_plan.dart' show PraxisReason;
import '../../symbols.dart';
import '../../theme.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import 'labels.dart';

class ReasonCard extends StatelessWidget {
  const ReasonCard(this.reason, {super.key, required this.onRead, required this.onHelp});

  final PraxisReason reason;
  // null ohne laufendes Programm
  final VoidCallback? onRead;
  final VoidCallback onHelp;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    return Panel(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(reasonText(reason), style: type.titleMedium),
          const SizedBox(height: 8),
          Text(praxisAsk, style: type.bodyLarge),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (onRead case final read?)
                OutlinedButton.icon(
                  onPressed: read,
                  icon: Icon(Icons.check_rounded, size: iconSize(context)),
                  label: const Text('Gelesen'),
                ),
              OutlinedButton.icon(
                onPressed: onHelp,
                icon: Symbol(Sym.help, size: iconSize(context), ink: p.ink, spark: p.ground),
                label: const Text('Hilfe'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class PraxisSigns extends StatelessWidget {
  const PraxisSigns({super.key});

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return SectionCard(
      heading: praxisHeading,
      children: [
        Text(praxisSoon, style: type.bodyLarge),
        for (final sign in praxisSigns)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ExcludeSemantics(child: Text('–  ', style: type.bodyLarge)),
              Expanded(child: Text(sign, style: type.bodyLarge)),
            ],
          ),
        Text(praxisLimits, style: type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft)),
      ],
    );
  }
}
