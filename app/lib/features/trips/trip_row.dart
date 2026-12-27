import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../jam/jam.dart' show JamStand;
import '../../theme.dart';
import 'trips.dart';

// baut zu jeder vollen Minute neu, damit Vergangenes ohne Neustart verschwindet
class EachMinute extends StatefulWidget {
  const EachMinute({super.key, required this.now, required this.builder});

  final DateTime Function() now;
  final Widget Function(BuildContext context, DateTime now) builder;

  @override
  State<EachMinute> createState() => _EachMinuteState();
}

class _EachMinuteState extends State<EachMinute> {
  late Timer _next;

  @override
  void initState() {
    super.initState();
    _arm();
  }

  void _arm() {
    final now = widget.now();
    final left = const Duration(minutes: 1) - Duration(seconds: now.second, milliseconds: now.millisecond);
    _next = Timer(left, () => setState(_arm));
  }

  @override
  void dispose() {
    _next.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, widget.now());
}

// Hinweis auf „Heute“, ab 18:00 am Vorabend bis zum Losgehen; sonst leer
class TripRow extends StatelessWidget {
  const TripRow({
    super.key,
    required this.trips,
    required this.prefs,
    this.jams = const {},
    this.now = DateTime.now,
    required this.onOpen,
    required this.onDismiss,
  });

  final List<Trip> trips;
  final Setting prefs;
  final Map<String, JamStand> jams;
  final DateTime Function() now;
  final VoidCallback onOpen;
  final ValueChanged<String> onDismiss;

  @override
  Widget build(BuildContext context) => EachMinute(
    now: now,
    builder: (context, now) {
      final due = prefs.tripsOn ? tripDue(trips, prefs, now) : null;
      if (due == null) return const SizedBox.shrink();
      final p = Palette.of(context);
      final trip = trips.firstWhere((t) => t.id == due.id);
      final text = tripRowText(trip, due, now, jam: jamMin(trip, jams, now));
      // der Abstand zur nächsten Zeile sitzt hier, leer bleibt sonst eine Lücke
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(text, style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: p.inkSoft)),
            // Textknöpfe haben 12 Innenabstand, so fluchtet die Aktion mit dem Satz darüber
            Transform.translate(
              offset: const Offset(-12, 0),
              child: Wrap(
                children: [
                  TextButton.icon(
                    onPressed: onOpen,
                    icon: Icon(Icons.arrow_forward_rounded, size: iconSize(context)),
                    label: Text('Ansehen', semanticsLabel: 'Ansehen, $text'),
                  ),
                  TextButton.icon(
                    onPressed: () => onDismiss(due.id),
                    style: TextButton.styleFrom(foregroundColor: p.inkSoft),
                    icon: Icon(Icons.close_rounded, size: iconSize(context)),
                    label: Text('Schließen', semanticsLabel: 'Schließen, $text'),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    },
  );
}
