import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../src/rust/api/pulse.dart';
import '../../theme.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import 'labels.dart';

const _atOnce = 5;

class WorkoutsCard extends StatefulWidget {
  const WorkoutsCard(
    this.workouts, {
    super.key,
    required this.week,
    required this.today,
    required this.onOpen,
    this.missing,
  });

  // die der letzten dreißig Tage, das letzte zuerst
  final List<WorkoutRow> workouts;
  final WeekMoves? week;
  final String today;
  final ValueChanged<WorkoutRow> onOpen;
  final Widget? missing;

  @override
  State<WorkoutsCard> createState() => _WorkoutsCardState();
}

class _WorkoutsCardState extends State<WorkoutsCard> {
  var _all = false;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final p = Palette.of(context);
    final count = widget.workouts.length;
    const inset = EdgeInsets.symmetric(horizontal: 16);
    return Panel(
      padding: const EdgeInsets.fromLTRB(0, 14, 0, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: inset,
            child: Semantics(container: true, header: true, child: Text(workoutsHeading, style: cardTitle(context))),
          ),
          if (widget.week case final week?)
            Padding(
              padding: inset + const EdgeInsets.only(top: 10),
              child: Text(weekText(week), style: type.titleMedium),
            ),
          if (widget.missing case final missing?)
            Padding(padding: inset + const EdgeInsets.only(top: 10), child: missing),
          const SizedBox(height: 6),
          for (final w in _all ? widget.workouts : widget.workouts.take(_atOnce))
            MergeSemantics(
              key: ValueKey(w.id),
              child: Semantics(
                button: true,
                child: InkWell(
                  onTap: () => widget.onOpen(w),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 9, 12, 9),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(workoutLine(w), style: type.titleMedium),
                              const SizedBox(height: 2),
                              Text(workoutWhen(w, widget.today), style: type.bodySmall!.copyWith(color: p.inkSoft)),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Icon(Icons.chevron_right_rounded, color: p.inkSoft),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          if (count > _atOnce)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => setState(() => _all = !_all),
                  icon: Icon(_all ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: iconSize(context)),
                  label: Text(_all ? 'Weniger zeigen' : 'Alle $count zeigen'),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
