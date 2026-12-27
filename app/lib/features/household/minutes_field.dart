import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import '../tasks/count_stepper.dart';
import 'rooms.dart';

class MinutesField extends StatelessWidget {
  const MinutesField({super.key, required this.minutes, required this.onChanged});

  final int? minutes;
  final ValueChanged<int?> onChanged;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const Heading('Dauer', padding: EdgeInsets.only(top: 8, bottom: 8)),
      ClearableStepper(
        label: 'Dauer',
        count: switch (minutes) {
          null => null,
          final min => min ~/ 5,
        },
        min: 1,
        max: 12,
        start: 1,
        text: (n) => '${n * 5}\u00a0min',
        lessTip: 'Kürzer',
        moreTip: 'Länger',
        onChanged: (n) => onChanged(n == null ? null : n * 5),
      ),
      const SizedBox(height: 8),
      Text(shortOnly, style: Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft)),
    ],
  );
}
