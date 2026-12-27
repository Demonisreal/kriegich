import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../theme.dart';

const formsOff = 'Aus heißt: kein Fragebogen in Heute. Ausgefüllte bleiben gespeichert.';
const medsOff =
    'Aus heißt: keine Medikamente in Heute und keine Erinnerungen an Einnahmen. Protokoll und Bestand bleiben.';

Future<void> switchMeds(BuildContext context, AppDb db, bool on, {required VoidCallback onUndo}) async {
  await db.setMedsOn(on, await db.today());
  if (!context.mounted) return;
  if (on) {
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
  } else {
    snack(
      context,
      'Medikamente sind aus.',
      undo: () async {
        await db.setMedsOn(true, await db.today());
        onUndo();
      },
    );
  }
}

// Schalter eines Bereichs, derselbe unter „Bereiche“ und auf der Seite, die sonst leer wäre
class AreaRow extends StatelessWidget {
  const AreaRow({
    super.key,
    required this.name,
    required this.off,
    this.note,
    required this.on,
    required this.onChanged,
  });

  final String name;
  // was fehlt, wenn er aus ist
  final String off;
  // steht statt off da, wenn die Gruppe schon sagt, was „aus“ heißt; TalkBack hört weiter off
  final String? note;
  final bool on;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final soft = type.bodySmall!.copyWith(color: Palette.of(context).inkSoft);
    return ListTileTheme.merge(
      // sonst bricht „Wochenrückblick“ bei 200 % mitten im Wort
      horizontalTitleGap: 4,
      child: SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: on,
        onChanged: onChanged,
        title: Text(name, semanticsLabel: note == null ? null : '$name. $off', style: type.titleMedium),
        subtitle: switch (note) {
          null => Text(off, style: soft),
          '' => null,
          final shown => ExcludeSemantics(child: Text(shown, style: soft)),
        },
      ),
    );
  }
}
