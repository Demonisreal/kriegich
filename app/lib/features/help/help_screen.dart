import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../theme.dart';
import '../history/anxiety_sheet.dart';
import '../history/labels.dart' show addTensionText, skillsHeading;
import '../signs/my_plan_screen.dart' show MyPlanRow;
import '../therapy/skills_screen.dart';
import '../therapy/tension_sheet.dart';
import '../today/today.dart';
import '../today/token_sheet.dart';
import 'hotlines.dart';
import 'plan_screen.dart';

class HelpScreen extends StatelessWidget {
  const HelpScreen({super.key, required this.db, required this.today});

  final AppDb db;
  final ValueListenable<Today?> today;

  Future<void> _dayOff(BuildContext context) async {
    final done = await showTokenSheet(context, today, (day) => tokenActions(db, day), askToday: true);
    if (done == null || !context.mounted) return;
    snack(context, done);
  }

  Future<void> _anxiety(BuildContext context) async {
    if (await showAnxietySheet(context, db) != null && context.mounted) snack(context, 'Eingetragen.');
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;

    return Scaffold(
      appBar: AppBar(title: const Text('Hilfe')),
      body: ListView(
        padding: EdgeInsets.fromLTRB(20, 8, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
        children: [
          Hotlines(db: db),
          PlanRow(db),
          ValueListenableBuilder(
            valueListenable: today,
            builder: (context, t, _) => t == null || !t.prefs.dbtOn
                ? const SizedBox.shrink()
                : Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final (icon, text, open) in [
                          (Icons.add_rounded, addTensionText, showTensionSheet),
                          (Icons.list_rounded, skillsHeading, openSkills),
                        ])
                          OutlinedButton.icon(
                            onPressed: () => open(context, db),
                            style: OutlinedButton.styleFrom(minimumSize: const Size(64, 56)),
                            icon: Icon(icon, size: iconSize(context)),
                            label: Text(text),
                          ),
                      ],
                    ),
                  ),
          ),
          ValueListenableBuilder(
            valueListenable: today,
            builder: (context, t, _) => t == null || !t.prefs.anxietyOn
                ? const SizedBox.shrink()
                : Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 12),
                      // fluchtet mit dem Text darüber wie die Vorschläge auf Heute
                      child: Transform.translate(
                        offset: const Offset(-12, 0),
                        child: TextButton.icon(
                          onPressed: () => _anxiety(context),
                          icon: Icon(Icons.edit_rounded, size: iconSize(context)),
                          label: const Text('Angst notieren'),
                        ),
                      ),
                    ),
                  ),
          ),
          ValueListenableBuilder(
            valueListenable: today,
            builder: (context, t, _) => t == null
                ? const SizedBox.shrink()
                : MyPlanRow(
                    db,
                    on: t.prefs.signsOn,
                    padding: EdgeInsets.only(top: t.prefs.anxietyOn || t.prefs.dbtOn ? 12 : 0),
                    onHelp: (page) => Navigator.pop(page),
                  ),
          ),
          // ohne Ziel gibt es noch nichts zu schonen, also auch keinen Knopf
          ValueListenableBuilder(
            valueListenable: today,
            builder: (context, t, _) {
              final s = t?.standing;
              if (t == null || s == null) return const SizedBox.shrink();
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 28),
                  Semantics(
                    header: true,
                    child: Text('Wenn heute nichts geht', style: type.labelMedium!.copyWith(color: p.inkSoft)),
                  ),
                  const SizedBox(height: 8),
                  if (quietLine(s, reminders: t.prefs.remindersOn) case final line?)
                    Text(line, style: type.bodyLarge)
                  else
                    OutlinedButton.icon(
                      onPressed: () => _dayOff(context),
                      icon: Icon(Icons.hotel_rounded, size: iconSize(context)),
                      label: const Text('Heute geht nichts'),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}
