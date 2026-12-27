import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import 'labels.dart';

Future<void> showMilestoneSheet(BuildContext context, int total, String reward) => showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (_) => MilestoneSheet(total: total, reward: reward),
);

class MilestoneSheet extends StatelessWidget {
  const MilestoneSheet({super.key, required this.total, required this.reward});

  final int total;
  final String reward;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Align(alignment: Alignment.centerLeft, child: _Cover(total)),
            const SizedBox(height: 20),
            Semantics(header: true, child: Text(milestoneTitle(total), style: type.headlineSmall)),
            if (reward.isNotEmpty) ...[const SizedBox(height: 6), Text(rewardText(reward), style: type.bodyLarge)],
            const SizedBox(height: 28),
            FilledButton(
              onPressed: () => Navigator.pop(context),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
              child: const Text('Schön'),
            ),
          ],
        ),
      ),
    );
  }
}

// wie das Tagescover in Heute, nur mit der Zahl statt des Wochentags
class _Cover extends StatelessWidget {
  const _Cover(this.total);

  final int total;

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: Container(
        width: 132,
        height: 132,
        padding: const EdgeInsets.all(12),
        decoration: const BoxDecoration(color: apricot, borderRadius: BorderRadius.all(Radius.circular(14))),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text(
              'Kriegich',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: onCover),
              textScaler: TextScaler.noScaling,
            ),
            // „365“ passt in 56 knapp, darum schrumpft die Zahl statt umzubrechen
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.bottomLeft,
              child: Text(
                '$total',
                textScaler: TextScaler.noScaling,
                style: const TextStyle(
                  fontSize: 56,
                  fontWeight: FontWeight.w800,
                  height: 0.9,
                  letterSpacing: -2,
                  color: onCover,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
