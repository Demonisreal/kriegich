import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import '../../work/work.dart';
import '../trips/trip_row.dart' show EachMinute;
import 'labels.dart';

// steht auf „Heute“, solange eine Runde läuft oder ihr Ergebnis wartet
class RoundRow extends StatelessWidget {
  const RoundRow({
    super.key,
    required this.round,
    this.now = DateTime.now,
    required this.onPhoto,
    required this.onStop,
    required this.onShow,
  });

  final RoundState round;
  final DateTime Function() now;
  final VoidCallback onPhoto;
  final VoidCallback onStop;
  final VoidCallback onShow;

  @override
  Widget build(BuildContext context) => switch (round) {
    (live: final live?, done: _, chosen: _) => EachMinute(
      now: now,
      builder: (context, now) {
        final waits = live.endAt == null && !live.ringing && live.startAt.isAfter(now);
        return _line(context, roundText(live, now), [
          if (roundClosing(live))
            (Icons.check_rounded, 'Ausmachen', onStop)
          else ...[
            (Icons.photo_camera_rounded, waits ? 'Schon anfangen' : 'Foto machen', onPhoto),
            (Icons.close_rounded, 'Aufhören', onStop),
          ],
        ]);
      },
    ),
    // geschlossen wird es dort, wo die Fotos und „Aufgabe abhaken“ zu sehen sind
    (live: _, done: _?, chosen: _) => _line(context, roundOver, [(Icons.arrow_forward_rounded, 'Ansehen', onShow)]),
    _ => const SizedBox.shrink(),
  };

  Widget _line(BuildContext context, String text, List<(IconData, String, VoidCallback)> buttons) {
    final p = Palette.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            text,
            style: Theme.of(context).textTheme.titleMedium!
                .copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
          ),
          // Textknöpfe haben 12 Innenabstand, so fluchtet die Aktion mit dem Satz darüber
          Transform.translate(
            offset: const Offset(-12, 0),
            child: Wrap(
              children: [
                for (final (i, (icon, word, onTap)) in buttons.indexed)
                  TextButton.icon(
                    onPressed: onTap,
                    style: i == 0 ? null : TextButton.styleFrom(foregroundColor: p.inkSoft),
                    icon: Icon(icon, size: iconSize(context)),
                    label: Text(word, semanticsLabel: '$word, $text'),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
