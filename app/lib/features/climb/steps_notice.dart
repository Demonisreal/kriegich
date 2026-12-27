import 'package:material_ui/material_ui.dart';

import '../../watch/daily.dart';
import '../../watch/watch.dart' show HealthState;
import '../pulse/labels.dart' show askNoMore, notAllowed;
import '../pulse/notice.dart';

const stepsInvite =
    'Kriegich kann deine Schritte aus Health Connect lesen. '
    'Ohne das zählen die Wege, die du mit „Weg merken“ aufnimmst.';
const stepsDenied = 'Gemerkte Wege zählen trotzdem.';
const stepsNowhere = 'Auf diesem Handy zählen deine gemerkten Wege.';
const stepsEmpty = 'Noch keine Schritte da. Sie kommen, sobald Health Connect welche hat.';
const stepsFailed = 'Health Connect antwortet gerade nicht. Dein Berg wartet.';

// woher die Schritte kommen, solange noch etwas fehlt; onRead liest sie über takeSteps
class StepsNotice extends StatelessWidget {
  const StepsNotice(this.daily, {super.key, required this.onRead});

  final Daily daily;
  final VoidCallback onRead;

  static const _steps = {DailyKind.steps};

  Future<void> _ask(BuildContext context) async {
    await daily.ask(_steps);
    if (context.mounted && daily.allows(DailyKind.steps)) onRead();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: daily,
    builder: (context, _) {
      if (daily.failed(_steps)) {
        return Notice(
          stepsFailed,
          action: (
            name: 'Noch mal versuchen',
            spoken: 'Schritte noch mal lesen',
            icon: Icons.refresh_rounded,
            tap: onRead,
          ),
        );
      }
      return switch (daily.phone) {
        null => const SizedBox.shrink(),
        HealthState.missing => const Notice(stepsNowhere),
        HealthState.outdated => Notice(
          'Health Connect fehlt oder ist zu alt.',
          action: (
            name: 'Im Play Store öffnen',
            spoken: 'Health Connect im Play Store öffnen',
            icon: Icons.open_in_new_rounded,
            tap: daily.watch.source.openStore,
          ),
        ),
        _ when daily.allows(DailyKind.steps) =>
          daily.stepsFound == false ? const Notice(stepsEmpty) : const SizedBox.shrink(),
        _ when daily.blocked(DailyKind.steps) => Notice(
          askNoMore,
          action: (
            name: 'In Android öffnen',
            spoken: 'Health Connect in Android öffnen',
            icon: Icons.open_in_new_rounded,
            tap: daily.watch.source.openSettings,
          ),
        ),
        _ when daily.unasked(_steps) => Notice(
          stepsInvite,
          action: (
            name: 'Schritte erlauben',
            spoken: null,
            icon: Icons.directions_walk_rounded,
            tap: () => _ask(context),
          ),
        ),
        _ => Notice(
          '${notAllowed('deine Schritte')} $stepsDenied',
          action: (
            name: 'Erlauben',
            spoken: 'Schritte lesen erlauben',
            icon: Icons.check_rounded,
            tap: () => _ask(context),
          ),
        ),
      };
    },
  );
}
