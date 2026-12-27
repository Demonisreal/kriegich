import 'package:material_ui/material_ui.dart';

import '../../src/rust/api/questionnaire.dart';
import '../../theme.dart';
import '../history/charts.dart';
import '../today/today.dart' show dayAndMonth;
import 'questionnaires.dart';

String lastFilled(List<QPoint>? points) => switch (points) {
  null => 'Kurve gerade nicht lesbar',
  [] => 'Noch nicht ausgefüllt',
  [..., final last] => 'Zuletzt am ${dayAndMonth(last.day)}',
};

// Verlauf eines Bogens; onFill liefert die neuen Punkte
class BogenScreen extends StatefulWidget {
  const BogenScreen({super.key, required this.bogen, required this.points, required this.onFill});

  final Bogen bogen;
  final List<QPoint>? points;
  final Future<List<QPoint>?> Function() onFill;

  @override
  State<BogenScreen> createState() => _BogenScreenState();
}

class _BogenScreenState extends State<BogenScreen> {
  late var _points = widget.points;
  var _open = false;

  Future<void> _fill() async {
    final points = await widget.onFill();
    if (mounted) setState(() => _points = points);
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final p = Palette.of(context);
    final soft = type.bodyLarge!.copyWith(color: p.inkSoft);
    final b = widget.bogen;
    final points = _points;
    final (min, max) = b.range;
    return Scaffold(
      appBar: AppBar(title: Text(b.name)),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 24) + sideInset(context),
        children: [
          Text('${b.about} ${b.items.length} Fragen, alle ${b.rhythmDays} Tage.', style: soft),
          const SizedBox(height: 24),
          if (points == null)
            Text('Die Kurve lässt sich gerade nicht berechnen. Deine Antworten sind gespeichert.', style: soft)
          else if (points.isEmpty)
            Text('Nach dem ersten Ausfüllen steht hier dein Verlauf.', style: soft)
          else ...[
            PointChart(
              min: min.toDouble(),
              max: max.toDouble(),
              points: [for (final q in points) (day: q.day, value: q.total)],
              first: points.first.day,
              last: points.last.day,
              labels: _open ? [for (final q in points) pointsText(b, q.total)] : null,
            ),
            const SizedBox(height: 8),
            Text('${lastFilled(points)}.', style: soft),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => setState(() => _open = !_open),
                style: TextButton.styleFrom(padding: EdgeInsets.zero),
                icon: Icon(_open ? Icons.visibility_off_rounded : Icons.visibility_rounded, size: iconSize(context)),
                label: Text(_open ? 'Punkte ausblenden' : 'Punkte zeigen'),
              ),
            ),
          ],
          const SizedBox(height: 24),
          Text('${b.title}. ${b.source}', style: type.bodySmall!.copyWith(color: p.inkSoft)),
        ],
      ),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.only(bottom: 16),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 0) + sideInset(context),
          child: FilledButton.icon(
            onPressed: _fill,
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            icon: Icon(Icons.edit_rounded, size: iconSize(context)),
            label: const Text('Ausfüllen'),
          ),
        ),
      ),
    );
  }
}
