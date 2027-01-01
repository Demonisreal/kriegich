import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../symbols.dart';
import '../../theme.dart';
import '../../update/update_run.dart';
import '../restore/restore_screen.dart';
import '../restore/restorer.dart';
import 'backup_sheet.dart';

class BackupScreen extends StatelessWidget {
  const BackupScreen(this.db, {super.key, this.restorer, this.updates});

  final AppDb db;
  final Restorer? restorer;
  final UpdateRun? updates;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final note = Theme.of(context).textTheme.bodySmall!.copyWith(color: p.inkSoft);
    return Scaffold(
      appBar: AppBar(title: const Text('Sicherung')),
      body: ListView(
        padding: EdgeInsets.fromLTRB(20, 8, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: () => showBackupSheet(context, db),
              icon: Symbol(Sym.backup, size: iconSize(context), ink: p.ink, spark: p.chip),
              label: const Text('Sicherung speichern'),
            ),
          ),
          const SizedBox(height: 8),
          Text('Eine verschlüsselte Datei mit deinen Einträgen. Leg sie woanders ab als auf dem Handy.', style: note),
          const SizedBox(height: 12),
          Text(
            'Mit Hausapotheke, Gesundheitsakte und den Fotos der Akte.',
            style: Theme.of(context).textTheme.bodyLarge,
          ),
          if (restorer case final restorer?) ...[
            const SizedBox(height: 24),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: () => openRestore(context, restorer, updates: updates),
                icon: Icon(Icons.settings_backup_restore_rounded, size: iconSize(context)),
                label: const Text('Sicherung einspielen'),
              ),
            ),
            const SizedBox(height: 8),
            Text('Holt alle Einträge aus einer Sicherungsdatei zurück.', style: note),
          ],
        ],
      ),
    );
  }
}
