import 'package:material_ui/material_ui.dart';

import '../shell/pick_time.dart';
import '../shell/suggestions.dart' show MarkedChip;
import '../tasks/labels.dart' show clock;

// sichtbar mindestens 48 hoch, im Raster so breit wie die Spalte
class PickPill extends StatelessWidget {
  const PickPill({
    super.key,
    required this.word,
    this.spoken,
    required this.picked,
    required this.onPick,
    this.fill = true,
    this.height = 48,
  });

  final String word;
  // was TalkBack statt word liest
  final String? spoken;
  final bool picked;
  final ValueChanged<bool> onPick;
  final bool fill;
  final double height;

  @override
  Widget build(BuildContext context) => ChoiceChip(
    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
    padding: EdgeInsets.zero,
    labelPadding: EdgeInsets.symmetric(horizontal: fill ? 2 : 14),
    label: ConstrainedBox(
      constraints: BoxConstraints(minHeight: height),
      child: Center(
        widthFactor: fill ? null : 1,
        heightFactor: 1,
        child: Text(
          word,
          semanticsLabel: spoken,
          textAlign: TextAlign.center,
          softWrap: true,
          maxLines: 2,
          style: const TextStyle(height: 1.2),
        ),
      ),
    ),
    selected: picked,
    onSelected: onPick,
  );
}

const pickGap = 4.0;

// gleich breite Spalten, auch wenn eine Reihe nicht voll wird
class PickGrid extends StatelessWidget {
  const PickGrid({super.key, required this.columns, required this.pills});

  final int columns;
  final List<Widget> pills;

  @override
  Widget build(BuildContext context) => Column(
    spacing: pickGap,
    children: [
      for (var from = 0; from < pills.length; from += columns)
        // bricht ein Wort um, werden alle in der Reihe so hoch
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: pickGap,
            children: [
              for (var i = from; i < from + columns; i++)
                Expanded(child: i < pills.length ? pills[i] : const SizedBox()),
            ],
          ),
        ),
    ],
  );
}

// Zahlen im Raster, 0 bis 5 über 6 bis 10, im schmalen Fenster vier je Reihe; noch mal tippen hebt die Wahl auf
class ScaleChips extends StatelessWidget {
  const ScaleChips({
    super.key,
    required this.about,
    required this.picked,
    required this.onPick,
    this.max = 10,
    this.step = 1,
    this.columns = 6,
    this.height = 48,
  });

  // liest TalkBack vor jeder Zahl
  final String about;
  final int? picked;
  final ValueChanged<int?> onPick;
  final int max;
  final int step;
  final int columns;
  final double height;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) => PickGrid(
        columns: box.maxWidth < columns * 48 + (columns - 1) * pickGap ? 4 : columns,
        pills: [
          for (var i = 0; i <= max; i += step)
            PickPill(
              word: '$i',
              spoken: '$about $i',
              picked: picked == i,
              onPick: (on) => onPick(on ? i : null),
              height: height,
            ),
        ],
      ),
    );
  }
}

typedef When = ({bool yesterday, TimeOfDay time});

DateTime whenAt(DateTime now, When when) {
  final at = DateTime(now.year, now.month, now.day - (when.yesterday ? 1 : 0), when.time.hour, when.time.minute);
  // später als jetzt geht nicht, dann eben jetzt
  return at.isAfter(now) ? now : at;
}

class WhenRow extends StatelessWidget {
  const WhenRow({super.key, required this.now, required this.when, required this.onChanged});

  final DateTime now;
  final When when;
  final ValueChanged<When> onChanged;

  Future<void> _pickTime(BuildContext context) async {
    final picked = await pickTime(context, from: when.time, help: 'Uhrzeit');
    if (picked != null) onChanged((yesterday: when.yesterday, time: picked));
  }

  @override
  Widget build(BuildContext context) {
    final at = whenAt(now, when);
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final (label, yesterday) in const [('Heute', false), ('Gestern', true)])
          ChoiceChip(
            label: Text(label),
            selected: when.yesterday == yesterday,
            onSelected: (_) => onChanged((yesterday: yesterday, time: when.time)),
          ),
        // Chip statt Pille, damit die Zeile gleich hoch bleibt
        MarkedChip(
          Icons.schedule_rounded,
          clock(at.hour * 60 + at.minute),
          spoken: 'Uhrzeit ${clock(at.hour * 60 + at.minute)}, ändern',
          onPressed: () => _pickTime(context),
        ),
      ],
    );
  }
}
