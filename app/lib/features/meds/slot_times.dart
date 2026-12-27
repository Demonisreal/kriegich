import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import '../shell/pick_time.dart';
import '../shell/suggestions.dart' show MarkedChip;
import '../tasks/labels.dart';

Future<int?> pickSlotTime(BuildContext context, [int? old]) async {
  final picked = await pickTime(
    context,
    from: TimeOfDay(hour: (old ?? 8 * 60) ~/ 60, minute: (old ?? 0) % 60),
    help: 'Einnahme um',
  );
  return picked == null ? null : picked.hour * 60 + picked.minute;
}

// die Uhrzeiten im Editor und beim Umstellen, „Nach dem Aufwachen“ steht als Chip darüber
class SlotTimes extends StatelessWidget {
  const SlotTimes({super.key, required this.slots, required this.onPick, required this.onRemove});

  final List<int> slots;
  final void Function([int? old]) onPick;
  final ValueChanged<int> onRemove;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final min in slots.where((s) => s != wakeSlot))
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: [
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Semantics(
                      container: true,
                      label: 'Einnahme um ${clock(min)}, ändern',
                      button: true,
                      excludeSemantics: true,
                      onTap: () => onPick(min),
                      child: ActionChip(label: Text(clock(min)), onPressed: () => onPick(min)),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Einnahme um ${clock(min)} entfernen',
                  onPressed: () => onRemove(min),
                  icon: Icon(Icons.close_rounded, color: Palette.of(context).inkSoft),
                ),
              ],
            ),
          ),
        MarkedChip(Icons.add_rounded, 'Uhrzeit', tooltip: 'Einnahmezeit hinzufügen', onPressed: onPick),
      ],
    );
  }
}
