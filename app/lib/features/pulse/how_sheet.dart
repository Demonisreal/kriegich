import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import '../../watch/daily.dart';
import 'labels.dart';

Future<void> showHow(BuildContext context, Daily daily) => showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (_) => _HowSheet(daily),
);

class _HowSheet extends StatelessWidget {
  const _HowSheet(this.daily);

  final Daily daily;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final icon = iconSize(context);
    final number = MediaQuery.textScalerOf(context).scale(22);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(header: true, child: Text(howHeading, style: type.headlineSmall)),
            const SizedBox(height: 12),
            for (final (i, step) in howSteps.indexed)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: MergeSemantics(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: number,
                        child: Text('${i + 1}.', style: type.bodyLarge),
                      ),
                      Expanded(child: Text(step, style: type.bodyLarge)),
                    ],
                  ),
                ),
              ),
            for (final text in howMore) ...[const SizedBox(height: 8), Text(text, style: type.bodyLarge)],
            const SizedBox(height: 16),
            ListenableBuilder(
              listenable: daily,
              builder: (context, _) => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // fehlt nur er, steht das nirgends sonst
                  if (!daily.unasked(bodyKinds) && !daily.allows(DailyKind.oxygen)) ...[
                    Text(notAllowed('deinen Sauerstoff'), style: type.bodyLarge),
                    const SizedBox(height: 8),
                    if (daily.blocked(DailyKind.oxygen))
                      Text(askNoMore, style: type.bodyLarge)
                    else
                      OutlinedButton.icon(
                        onPressed: () => daily.ask(const {DailyKind.oxygen}),
                        icon: Icon(Icons.check_rounded, size: icon),
                        label: const Text('Erlauben', semanticsLabel: 'Sauerstoff lesen erlauben'),
                      ),
                    const SizedBox(height: 16),
                  ],
                  OutlinedButton.icon(
                    onPressed: daily.watch.source.openSettings,
                    icon: Icon(Icons.open_in_new_rounded, size: icon),
                    label: const Text('Health Connect öffnen'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
