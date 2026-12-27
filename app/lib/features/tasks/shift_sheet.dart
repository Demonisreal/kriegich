import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import '../today/today.dart' show daysBefore;
import 'labels.dart';

// rechnet erst beim Speichern, um 04:00 kann „Morgen“ ein anderer Tag geworden sein; day null heißt weglegen
typedef ShiftTo = ({String? day, String done}) Function(String today);

ShiftTo _in(int days, String word) =>
    (today) => (day: daysBefore(today, -days), done: 'Auf $word verschoben.');

// ein Tag vor heute ließe die Tage dazwischen im Nachhinein verpasst aussehen
ShiftTo _on(String day, String word) =>
    (today) =>
        day.compareTo(today) < 0 ? (day: today, done: 'Heute wieder dran.') : (day: day, done: 'Auf $word verschoben.');

Future<ShiftTo?> showShiftSheet(BuildContext context, {required String day, bool putAway = false}) =>
    showModalBottomSheet<ShiftTo>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => ShiftSheet(day: day, putAway: putAway),
    );

class ShiftSheet extends StatelessWidget {
  const ShiftSheet({super.key, required this.day, required this.putAway});

  final String day;
  final bool putAway;

  Future<void> _otherDay(BuildContext context) async {
    final first = DateTime.parse(daysBefore(day, -1));
    final picked = await showDatePicker(
      context: context,
      initialDate: first,
      firstDate: first,
      lastDate: DateTime.parse(daysBefore(day, -365)),
      helpText: 'Wieder dran am',
    );
    if (picked == null || !context.mounted) return;
    final to = picked.toIso8601String().substring(0, 10);
    Navigator.pop(context, _on(to, shortDay(to)));
  }

  @override
  Widget build(BuildContext context) {
    final weekday = DateTime.parse(day).weekday;
    Widget chip(String word, ShiftTo to) => ActionChip(label: Text(word), onPressed: () => Navigator.pop(context, to));

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              header: true,
              child: Text('Wann passt es besser?', style: Theme.of(context).textTheme.headlineSmall),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                chip('Morgen', _in(1, 'morgen')),
                chip('Übermorgen', _in(2, 'übermorgen')),
                // ab Donnerstag ist Samstag schon übermorgen
                if (weekday <= DateTime.wednesday) chip('Samstag', _on(daysBefore(day, weekday - 6), 'Samstag')),
                ActionChip(label: const Text('Anderer Tag'), onPressed: () => _otherDay(context)),
              ],
            ),
            if (!putAway) ...[
              const SizedBox(height: 20),
              Text(
                'Oder ohne neuen Tag. Du findest sie dann unter „Aufgaben“.',
                style: Theme.of(context).textTheme.bodyLarge!.copyWith(color: Palette.of(context).inkSoft),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () => Navigator.pop<ShiftTo>(context, (_) => (day: null, done: 'Weggelegt.')),
                icon: Icon(Icons.inventory_2_rounded, size: iconSize(context)),
                label: const Text('Weglegen'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
