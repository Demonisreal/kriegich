import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../symbols.dart';
import '../../theme.dart';
import '../history/charts.dart';
import '../history/check_fields.dart' show FoldRow;
import '../history/labels.dart';
import '../settings/settings_group.dart';
import '../shell/section_card.dart';
import '../tasks/labels.dart' show clock;
import '../today/today.dart' show dayAndMonth;
import 'dbt_screen.dart';
import 'skills_screen.dart';
import 'therapy_parts.dart';

// Spannung, Tagebuchkarte und Skills auf der Seite „Therapie“
class DbtSection extends StatelessWidget {
  const DbtSection({super.key, required this.db, required this.month, required this.onReload});

  final AppDb db;
  final TherapyMonth month;
  final Future<void> Function() onReload;

  Future<void> _drop(BuildContext context, TensionRow row) async {
    await db.deleteTension(row.id);
    await onReload();
    if (!context.mounted) return;
    snack(
      context,
      'Gelöscht: ${_entry(row)}',
      undo: () => db.deleteTension(row.id, deleted: false).then((_) => onReload()),
    );
  }

  static String _entry(TensionRow row) =>
      '${clock(row.at.hour * 60 + row.at.minute)} · $tensionHeading\u00a0${row.value}';

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final soft = type.bodyLarge!.copyWith(color: p.inkSoft);
    final TherapyMonth(:tension, :tensionToday, :diary, :skills) = month;
    final weeks = {for (final w in diary.reversed) w.start};

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 4),
        SectionCard(
          heading: tensionHeading,
          children: [
            if (tension.isEmpty)
              Text('Kein Eintrag in den letzten 30 Tagen.', style: soft)
            else ...[
              Text('Je Tag der höchste Wert.', style: soft),
              PointChart(
                min: 0,
                max: 100,
                points: [for (final d in tension) (day: d.day, value: d.max.toDouble())],
                first: tension.first.day,
                last: tension.last.day,
              ),
              FoldRow(
                title: 'Tage mit Eintrag',
                brief: 'Zuletzt am ${dayAndMonth(tension.last.day)}',
                children: [
                  for (final d in tension.reversed)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Text('${dayAndMonth(d.day)}: ${tensionDayText(d)}', style: type.bodyMedium),
                    ),
                ],
              ),
            ],
            if (tensionToday.isNotEmpty)
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Heading('Heute', padding: EdgeInsets.zero),
                  for (final row in tensionToday)
                    Row(
                      children: [
                        Expanded(child: Text(_entry(row), style: type.bodyMedium)),
                        IconButton(
                          onPressed: () => _drop(context, row),
                          tooltip: '${_entry(row)} löschen',
                          icon: Icon(Icons.close_rounded, color: p.inkSoft, size: 20),
                        ),
                      ],
                    ),
                ],
              ),
          ],
        ),
        SectionCard(
          heading: diaryHeading,
          children: [
            Text(
              weeks.isEmpty
                  ? 'Keine Werte in den letzten 30 Tagen. Die Karte steht unten im Abend-Check.'
                  : 'Schnitt je Woche, von 0 bis 5.',
              style: soft,
            ),
            for (final start in weeks)
              MergeSemantics(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(weekFrom(start), style: type.titleMedium),
                    for (final line in diaryWeekLines(diary.where((w) => w.start == start), month.fields))
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(line, style: type.bodyMedium!.copyWith(color: p.inkSoft)),
                      ),
                  ],
                ),
              ),
          ],
        ),
        SettingsGroup(
          dbtName,
          rows: [
            SettingsRow(
              sym: Sym.heart,
              name: skillsHeading,
              status: skillsBrief(skills.where((s) => s.high).length, skills.where((s) => !s.high).length),
              onTap: () => openSkills(context, db).then((_) => onReload()),
            ),
            SettingsRow(
              sym: Sym.form,
              name: dbtScreenName,
              status: 'Schwelle ${month.prefs.tensionAt}, Felder der Tagebuchkarte',
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute<void>(builder: (_) => DbtScreen(db: db)),
              ).then((_) => onReload()),
            ),
          ],
        ),
      ],
    );
  }
}
