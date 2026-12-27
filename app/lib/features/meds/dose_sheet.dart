import 'package:material_ui/material_ui.dart';

import '../../src/rust/api/therapy.dart' show doseDayBounds;
import '../../theme.dart';
import '../history/labels.dart';
import '../shell/pick_time.dart';
import '../today/today.dart' show dateLabel;

enum DoseAct { move, delete }

Future<DoseAct?> showDoseSheet(BuildContext context, String title) => showModalBottomSheet<DoseAct>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (sheet) => SafeArea(
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(header: true, child: Text(title, style: Theme.of(sheet).textTheme.headlineSmall)),
          const SizedBox(height: 4),
          Text(doseDayHint, style: Theme.of(sheet).textTheme.bodyMedium!.copyWith(color: Palette.of(sheet).inkSoft)),
          const SizedBox(height: 20),
          OutlinedButton(onPressed: () => Navigator.pop(sheet, DoseAct.move), child: const Text('Tag ändern')),
          const SizedBox(height: 8),
          TextButton.icon(
            onPressed: () => Navigator.pop(sheet, DoseAct.delete),
            icon: const Icon(Icons.delete_outline_rounded),
            label: const Text('Löschen'),
          ),
        ],
      ),
    ),
  ),
);

// springt der App-Tag zurück, läge der letzte Tag vor dem ersten
(String, String) doseDays({
  required String start,
  required String today,
  String? prev,
  String? next,
  required bool moving,
}) {
  final (first, last) = doseDayBounds(start: start, today: today, prev: prev, next: next, moving: moving);
  return (first, last.compareTo(first) < 0 ? first : last);
}

Future<String?> pickDoseDay(
  BuildContext context, {
  required String day,
  required String first,
  required String last,
}) async {
  final picked = await pickDate(
    context,
    from: DateTime.parse(day.compareTo(last) > 0 ? last : day),
    first: DateTime.parse(first),
    last: DateTime.parse(last),
    help: 'Neue Dosis ab',
  );
  return picked?.toIso8601String().substring(0, 10);
}

// day null heißt „Nur Schreibweise geändert“, ganz ohne Antwort geht es zurück in den Editor
typedef DoseAnswer = ({String? day});

Future<DoseAnswer?> askDoseDay(
  BuildContext context, {
  required String step,
  required String first,
  required String last,
}) => showDialog<DoseAnswer>(
  context: context,
  animationStyle: modalMotion(context),
  builder: (_) => _DoseDialog(step: step, first: first, last: last),
);

class _DoseDialog extends StatefulWidget {
  const _DoseDialog({required this.step, required this.first, required this.last});

  final String step;
  final String first;
  final String last;

  @override
  State<_DoseDialog> createState() => _DoseDialogState();
}

class _DoseDialogState extends State<_DoseDialog> {
  late var _day = widget.last;

  Future<void> _pick() async {
    final picked = await pickDoseDay(context, day: _day, first: widget.first, last: widget.last);
    if (picked != null) setState(() => _day = picked);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Ab wann gilt die neue Dosis?'),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.step),
          const SizedBox(height: 12),
          OutlinedButton(onPressed: _pick, child: Text(dateLabel(_day))),
          const SizedBox(height: 4),
          TextButton(
            onPressed: () => Navigator.pop<DoseAnswer>(context, (day: null)),
            // Text fluchtet mit dem Satz darüber, auch bei großer Schrift
            style: TextButton.styleFrom(padding: EdgeInsets.zero),
            child: const Text('Nur Schreibweise geändert'),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Abbrechen')),
        TextButton(onPressed: () => Navigator.pop<DoseAnswer>(context, (day: _day)), child: const Text('Speichern')),
      ],
    );
  }
}
