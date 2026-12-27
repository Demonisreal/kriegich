import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../theme.dart';
import '../today/today.dart' show dayAndMonth;
import 'charts.dart';
import 'form_sheet.dart';
import 'history.dart';
import 'labels.dart';

typedef DayFieldSection = ({String heading, List<Widget> children});

// die Abschnitte nach „Schlaf“; Konsum und Beschwerden fehlen ohne Einträge
List<DayFieldSection> dayFieldSections(BuildContext context, History h, {required void Function([Weight?]) onWeight}) {
  final consumed = [
    for (final w in h.therapy.consumption.reversed)
      if (w.days > 0) (w.start, [consumptionWeekText(w)]),
  ];
  final felt = <String, List<String>>{};
  for (final w in h.therapy.symptoms) {
    felt.putIfAbsent(w.start, () => []).add(symptomWeekText(w));
  }
  final eaten = [
    for (final w in h.therapy.body.reversed)
      if (w.appetite case final mean?) (w.start, [appetiteWeekText(mean)]),
  ];

  return [
    if (h.prefs.consumptionOn && consumed.isNotEmpty)
      (heading: consumptionHeading, children: [for (final (start, lines) in consumed) _Week(start, lines)]),
    if (h.prefs.symptomsOn && felt.isNotEmpty)
      (
        heading: symptomsHeading,
        children: [
          for (final MapEntry(key: start, value: lines) in felt.entries.toList().reversed) _Week(start, lines),
        ],
      ),
    // auch leer, sonst gäbe es keinen Weg zum ersten Gewicht
    if (h.prefs.bodyOn)
      (
        heading: bodyHeading,
        children: [
          for (final (start, lines) in eaten) _Week(start, lines),
          if (h.weights.isNotEmpty) ...[
            _WeightChart(h.weights),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(lastWeight(h.weights.last.day, h.weights.last.weightG)),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => onWeight(h.weights.last),
            ),
          ],
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: onWeight,
              icon: Icon(Icons.add_rounded, size: iconSize(context)),
              label: const Text('Gewicht'),
            ),
          ),
        ],
      ),
  ];
}

// Zusatz unter „Schlaf“
List<Widget> diaryWeeks(History h) => [
  if (h.prefs.sleepDiaryOn)
    for (final w in h.therapy.sleepDiary.reversed)
      if (w.latencyMin != null || w.rested != null) _Week(w.start, [diaryWeekText(w)]),
];

class _Week extends StatelessWidget {
  const _Week(this.start, this.lines);

  final String start;
  final List<String> lines;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return MergeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(weekFrom(start), style: type.bodySmall!.copyWith(color: Palette.of(context).inkSoft)),
          for (final line in lines) Text(line, style: type.bodyLarge),
        ],
      ),
    );
  }
}

class _WeightChart extends StatelessWidget {
  const _WeightChart(this.weights);

  final List<Weight> weights;

  @override
  Widget build(BuildContext context) {
    final kilos = [for (final w in weights) w.weightG / 1000];
    return PointChart(
      // Luft nach oben und unten, sonst sähe ein halbes Kilo wie ein Absturz aus
      min: kilos.reduce(min) - 2,
      max: kilos.reduce(max) + 2,
      points: [for (final (i, w) in weights.indexed) (day: w.day, value: kilos[i])],
      first: weights.first.day,
      last: weights.last.day,
    );
  }
}

// „70,5“ in Gramm, null bei etwas anderem als 20 bis 400 kg
int? gramsOf(String text) {
  final kilos = double.tryParse(text.trim().replaceAll(',', '.'));
  return kilos == null || kilos < 20 || kilos > 400 ? null : (kilos * 10).round() * 100;
}

// grams null heißt löschen
typedef Weighed = ({int? grams});

Future<Weighed?> askWeight(BuildContext context, Weight? row) => showModalBottomSheet<Weighed>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (_) => _WeightSheet(row),
);

class _WeightSheet extends StatefulWidget {
  const _WeightSheet(this.row);

  final Weight? row;

  @override
  State<_WeightSheet> createState() => _WeightSheetState();
}

class _WeightSheetState extends State<_WeightSheet> {
  late final _before = widget.row == null ? '' : decimal(widget.row!.weightG / 1000);
  late final _kilos = TextEditingController(text: _before);

  @override
  void dispose() {
    _kilos.dispose();
    super.dispose();
  }

  void _save() {
    final grams = gramsOf(_kilos.text);
    if (grams != null) Navigator.pop<Weighed>(context, (grams: grams));
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return SaveScope(
      changed: _kilos.text != _before,
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(header: true, child: Text('Gewicht', style: type.headlineSmall)),
                const SizedBox(height: 4),
                Text(
                  widget.row == null
                      ? 'Gilt für heute. Ein neuer Wert ersetzt den alten.'
                      : 'Eintrag vom ${dayAndMonth(widget.row!.day)}.',
                  style: type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft),
                ),
                const Heading('In Kilogramm'),
                Semantics(
                  label: 'Gewicht in Kilogramm',
                  child: TextField(
                    controller: _kilos,
                    autofocus: true,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    textInputAction: TextInputAction.done,
                    decoration: const InputDecoration(hintText: 'z. B. 70,5'),
                    onChanged: (_) => setState(() {}),
                    onSubmitted: (_) => _save(),
                  ),
                ),
                const SizedBox(height: 28),
                FilledButton.icon(
                  onPressed: gramsOf(_kilos.text) == null ? null : _save,
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                  icon: Icon(Icons.check_rounded, size: iconSize(context)),
                  label: const Text('Speichern'),
                ),
                if (widget.row != null) ...[
                  const SizedBox(height: 8),
                  TextButton.icon(
                    onPressed: () => Navigator.pop<Weighed>(context, (grams: null)),
                    icon: const Icon(Icons.delete_outline_rounded),
                    label: const Text('Eintrag löschen'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
