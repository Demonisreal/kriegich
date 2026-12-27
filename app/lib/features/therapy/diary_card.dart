import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../src/rust/api/therapy.dart' show diaryOffer;
import '../../symbols.dart';
import '../../theme.dart';
import '../help/hotlines.dart';
import '../history/check_fields.dart' show FoldRow, nothingYet;
import '../history/labels.dart';
import '../history/scale_part.dart';

typedef DiaryForm = ({List<DiaryField> fields, List<Skill> skills});

// letzte Zeile im Abend-Check; Drang gehört in der DBT zum Alltag, darum bietet sie Hilfe nur an
class DiaryFold extends StatelessWidget {
  const DiaryFold({
    super.key,
    required this.form,
    required this.diary,
    required this.onChanged,
    required this.onSkills,
    required this.onHelp,
  });

  final DiaryForm form;
  final Diary diary;
  final ValueChanged<Diary> onChanged;
  final VoidCallback onSkills;
  final VoidCallback onHelp;

  void _rate(String id, int? strength) => onChanged((
    values: strength == null ? ({...diary.values}..remove(id)) : {...diary.values, id: strength},
    acted: diary.acted,
    skills: diary.skills,
  ));

  Set<String> _toggled(Set<String> ids, String id, bool on) => on ? {...ids, id} : ({...ids}..remove(id));

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final soft = type.bodyMedium!.copyWith(color: p.inkSoft);
    final offers = diaryOffer(
      values: [for (final MapEntry(:key, :value) in diary.values.entries) (key, value)],
      urges: [
        for (final f in form.fields)
          if (f.kind == DiaryKind.urge) f.id,
      ],
      acted: [...diary.acted],
    );

    List<Widget> field(DiaryField f) => [
      Heading(f.label, padding: const EdgeInsets.only(top: 12, bottom: 8)),
      ScaleChips(about: f.label, max: 5, picked: diary.values[f.id], onPick: (n) => _rate(f.id, n)),
      if (f.kind == DiaryKind.urge) ...[
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: PickPill(
            word: actedWord,
            spoken: '${f.label}, $actedWord',
            picked: diary.acted.contains(f.id),
            onPick: (on) =>
                onChanged((values: diary.values, acted: _toggled(diary.acted, f.id, on), skills: diary.skills)),
            fill: false,
          ),
        ),
        if (offers.contains(f.id)) _Offer(onSkills: onSkills),
      ],
    ];

    return FoldRow(
      title: diaryHeading,
      brief: sameDiary(diary, noDiary) ? nothingYet : 'eingetragen',
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(diaryScale, style: soft),
            TextButton.icon(
              onPressed: onHelp,
              style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
              icon: Symbol(Sym.help, size: iconSize(context), ink: p.ink, spark: p.chip),
              label: const Text('Hilfe'),
            ),
          ],
        ),
        for (final kind in DiaryKind.values)
          if (form.fields.where((f) => f.kind == kind).toList() case final own when own.isNotEmpty) ...[
            const SizedBox(height: 12),
            Semantics(header: true, child: Text(diaryKindNames[kind]!, style: type.titleMedium)),
            for (final f in own) ...field(f),
          ],
        if (form.skills.isNotEmpty) ...[
          const SizedBox(height: 24),
          Semantics(header: true, child: Text(usedSkills, style: type.titleMedium)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final s in form.skills)
                PickPill(
                  word: s.name,
                  spoken: '${s.name}, genutzt',
                  picked: diary.skills.contains(s.id),
                  onPick: (on) =>
                      onChanged((values: diary.values, acted: diary.acted, skills: _toggled(diary.skills, s.id, on))),
                  fill: false,
                ),
            ],
          ),
        ],
      ],
    );
  }
}

class _Offer extends StatelessWidget {
  const _Offer({required this.onSkills});

  final VoidCallback onSkills;

  @override
  Widget build(BuildContext context) {
    final flat = TextButton.styleFrom(padding: const EdgeInsets.only(right: 12));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 8),
        Semantics(liveRegion: true, child: Text(offerText, style: Theme.of(context).textTheme.bodyLarge)),
        Wrap(
          spacing: 12,
          children: [
            TextButton.icon(
              onPressed: onSkills,
              style: flat,
              icon: Icon(Icons.list_rounded, size: iconSize(context)),
              label: const Text(skillsHeading),
            ),
            TextButton.icon(
              onPressed: () => dial(context, seelsorge),
              style: flat,
              icon: Icon(Icons.call_rounded, size: iconSize(context)),
              label: const Text('Telefonseelsorge', semanticsLabel: 'Telefonseelsorge anrufen'),
            ),
          ],
        ),
      ],
    );
  }
}
