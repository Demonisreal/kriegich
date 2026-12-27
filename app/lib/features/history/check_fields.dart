import 'package:material_ui/material_ui.dart';

import '../../src/rust/api/therapy.dart' show Complaint, Substance;
import '../../theme.dart';
import '../shell/suggestions.dart' show MarkedChip;
import '../tasks/count_stepper.dart';
import 'evening_check.dart' show MoodPills;
import 'labels.dart';

const nothingYet = 'noch nichts';

// Zeile im Abend-Check: zugeklappt nur der Kurzstand, damit an müden Abenden nichts wartet
class FoldRow extends StatelessWidget {
  const FoldRow({super.key, this.about, required this.title, required this.brief, required this.children});

  // liest TalkBack vor dem Titel
  final String? about;
  final String title;
  final String brief;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 12),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      shape: const Border(),
      collapsedShape: const Border(),
      iconColor: p.inkSoft,
      collapsedIconColor: p.inkSoft,
      expansionAnimationStyle: modalMotion(context),
      title: Text(title, semanticsLabel: about == null ? null : '$about, $title', style: type.titleMedium),
      subtitle: Text(brief, style: type.bodyMedium!.copyWith(color: p.inkSoft)),
      children: children,
    );
  }
}

const _less = {
  Substance.caffeine: 'Eine Tasse weniger',
  Substance.alcohol: 'Ein Glas weniger',
  Substance.nicotine: 'Eine Zigarette weniger',
};
const _more = {
  Substance.caffeine: 'Eine Tasse mehr',
  Substance.alcohol: 'Ein Glas mehr',
  Substance.nicotine: 'Eine Zigarette mehr',
};

class ConsumptionRow extends StatelessWidget {
  const ConsumptionRow({
    super.key,
    required this.amounts,
    required this.before,
    required this.yesterday,
    required this.onChanged,
  });

  final Map<Substance, int> amounts;
  // vom Tag davor, zum Übernehmen
  final Map<Substance, int> before;
  // der Abend-Check trägt selbst schon gestern nach
  final bool yesterday;
  final ValueChanged<Map<Substance, int>> onChanged;

  @override
  Widget build(BuildContext context) {
    final same = '${yesterday ? 'am Tag davor' : 'gestern'}: ${consumptionText(before)}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FoldRow(
          title: consumptionHeading,
          brief: amounts.isEmpty ? nothingYet : consumptionText(amounts),
          children: [
            for (final kind in Substance.values) ...[
              Heading(substanceFields[kind]!),
              ClearableStepper(
                label: substanceFields[kind]!,
                count: amounts[kind],
                max: kind == Substance.nicotine ? 60 : 20,
                start: 1,
                startLess: 0,
                text: (n) => '$n',
                lessTip: _less[kind]!,
                moreTip: _more[kind]!,
                onChanged: (n) => onChanged(n == null ? ({...amounts}..remove(kind)) : {...amounts, kind: n}),
              ),
            ],
          ],
        ),
        if (amounts.isEmpty && before.isNotEmpty)
          MarkedChip(
            Icons.add_rounded,
            'Wie $same',
            spoken: 'Konsum wie $same',
            maxLines: 6,
            onPressed: () => onChanged({...before}),
          ),
      ],
    );
  }
}

class SymptomRow extends StatelessWidget {
  const SymptomRow({super.key, required this.strengths, required this.onChanged});

  final Map<Complaint, int> strengths;
  final ValueChanged<Map<Complaint, int>> onChanged;

  @override
  Widget build(BuildContext context) {
    return FoldRow(
      title: symptomsHeading,
      brief: strengths.isEmpty ? nothingYet : symptomsText(strengths),
      children: [
        for (final kind in Complaint.values) ...[
          Heading(complaintNames[kind]!),
          MoodPills(
            about: complaintNames[kind],
            words: const ['keine', ...strengthNames],
            // Pillen zählen ab 1, die Stärke ab 0
            picked: strengths[kind] == null ? null : strengths[kind]! + 1,
            onPick: (v) => onChanged(v == null ? ({...strengths}..remove(kind)) : {...strengths, kind: v - 1}),
          ),
        ],
      ],
    );
  }
}

class AppetiteFold extends StatelessWidget {
  const AppetiteFold({super.key, required this.level, required this.onChanged});

  final int? level;
  final ValueChanged<int?> onChanged;

  @override
  Widget build(BuildContext context) {
    return FoldRow(
      title: 'Appetit',
      brief: level == null ? nothingYet : appetiteWords[level! - 1],
      children: [MoodPills(about: 'Appetit', words: appetiteWords, picked: level, onPick: onChanged)],
    );
  }
}
