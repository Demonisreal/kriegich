import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import '../../watch/watch.dart';
import '../history/evening_check.dart' show nightText;
import '../today/today.dart' show dayAndMonth;

// steht unter dem Schalter „Schlaf von der Uhr“ und im Schlaftagebuch: was noch fehlt oder was zuletzt kam
class WatchPanel extends StatelessWidget {
  const WatchPanel(this.watch, {super.key, this.padding});

  final Watch watch;
  // ohne Angabe eingerückt wie der Schalter darüber
  final EdgeInsets? padding;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: watch,
    builder: (context, _) {
      final state = watch.state;
      if (state == null && !watch.failed) return const SizedBox.shrink();
      final (text, button) = switch (state) {
        _ when watch.failed => (
          'Health Connect antwortet gerade nicht.',
          (
            name: 'Noch mal versuchen',
            spoken: 'Schlaf noch mal lesen',
            icon: Icons.refresh_rounded,
            tap: () => watch.refresh(soon: true),
          ),
        ),
        HealthState.missing => ('Auf diesem Handy gibt es Health Connect nicht. Trag deinen Schlaf selbst ein.', null),
        HealthState.outdated => (
          'Health Connect fehlt oder ist zu alt.',
          (
            name: 'Im Play Store öffnen',
            spoken: 'Health Connect im Play Store öffnen',
            icon: Icons.open_in_new_rounded,
            tap: watch.source.openStore,
          ),
        ),
        HealthState.denied when watch.blocked => (
          'Kriegich darf deinen Schlaf nicht lesen, und Android fragt nicht noch mal. '
              'Tippe in Health Connect auf die App-Berechtigungen und dann auf Kriegich. Erlaube dort den Schlaf.',
          (
            name: 'In Android öffnen',
            spoken: 'Health Connect in Android öffnen',
            icon: Icons.open_in_new_rounded,
            tap: watch.source.openSettings,
          ),
        ),
        HealthState.denied => (
          'Kriegich darf deinen Schlaf noch nicht lesen.',
          (name: 'Erlauben', spoken: 'Schlaf lesen erlauben', icon: Icons.check_rounded, tap: watch.ask),
        ),
        _ => (
          switch (watch.last) {
            null =>
              'Noch kein Schlaf da. Öffne in Samsung Health die „Einstellungen“, tippe auf „Health Connect“ '
                  'und erlaube dort den Schlaf.',
            final night => 'Zuletzt: Nacht zum ${dayAndMonth(night.day)}, ${nightText(night.watchMin!)}.',
          },
          null,
        ),
      };
      return Padding(
        padding: padding ?? EdgeInsets.only(left: MediaQuery.textScalerOf(context).scale(10) < 15 ? 16 : 0, bottom: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(liveRegion: true, child: Text(text, style: Theme.of(context).textTheme.bodyLarge)),
            if (button != null) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: button.tap,
                icon: Icon(button.icon, size: iconSize(context)),
                label: Text(button.name, semanticsLabel: button.spoken),
              ),
            ],
          ],
        ),
      );
    },
  );
}
