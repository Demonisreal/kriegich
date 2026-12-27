import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/pulse.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../sleep/labels.dart' show napText, notCounted;
import '../today/today.dart' show dateLabel;
import '../trips/trips.dart' show clockOf;
import 'labels.dart';

Future<void> showWorkout(BuildContext context, AppDb db, WorkoutRow workout, {required bool numbers}) async {
  final dropped = await showModalBottomSheet<bool>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    sheetAnimationStyle: modalMotion(context),
    builder: (_) => _WorkoutSheet(db: db, workout: workout, numbers: numbers),
  );
  if (dropped != true || !context.mounted) return;
  snack(
    context,
    workoutDropped,
    undo: () async {
      try {
        await db.countWorkout(workout.id, true);
      } catch (e) {
        logCause('Training nicht zurückgeholt', e);
        if (context.mounted) snack(context, notSaved);
      }
    },
  );
}

class _WorkoutSheet extends StatefulWidget {
  const _WorkoutSheet({required this.db, required this.workout, required this.numbers});

  final AppDb db;
  final WorkoutRow workout;
  final bool numbers;

  @override
  State<_WorkoutSheet> createState() => _WorkoutSheetState();
}

class _WorkoutSheetState extends State<_WorkoutSheet> {
  var _busy = false;
  var _failed = false;

  Future<void> _drop() async {
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      await widget.db.countWorkout(widget.workout.id, false);
      if (mounted) closeRoute(context, true);
    } catch (e) {
      logCause('Training nicht weggenommen', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final w = widget.workout;
    return SaveScope(
      busy: _busy,
      changed: false,
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // kurze Zeilen allein ließen das Blatt schmal werden
              SizedBox(
                width: double.infinity,
                child: Semantics(header: true, child: Text(workoutName(w.kind), style: type.headlineSmall)),
              ),
              const SizedBox(height: 8),
              Text(dateLabel(w.day), style: type.bodyLarge),
              const SizedBox(height: 4),
              Text(
                '${clockOf(w.startAt)} bis ${clockOf(w.endAt)} · ${napText(workoutMinutes(w))}',
                style: type.bodyLarge!.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
              ),
              if (w.bpm case final bpm? when widget.numbers) ...[
                const SizedBox(height: 4),
                Text('Puls im Schnitt etwa\u00a0$bpm', style: type.bodyLarge),
              ],
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: _busy ? null : _drop,
                icon: Icon(Icons.remove_circle_outline_rounded, size: iconSize(context)),
                label: const Text(notCounted),
              ),
              if (_failed) ...[
                const SizedBox(height: 16),
                Semantics(container: true, liveRegion: true, child: Text(notSaved, style: type.bodyLarge)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
