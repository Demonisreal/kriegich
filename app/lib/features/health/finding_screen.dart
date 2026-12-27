import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/health.dart';
import '../../theme.dart';
import '../shell/camera_screen.dart' show PhotoKit;
import '../shell/editor_page.dart' show Change;
import '../shell/own_photo.dart';
import '../shell/section_card.dart';
import 'fields.dart';
import 'finding_editor.dart';
import 'health.dart';
import 'practice_screen.dart';

class FindingScreen extends StatefulWidget {
  const FindingScreen({super.key, required this.db, required this.kit, required this.finding});

  final AppDb db;
  final PhotoKit kit;
  final Finding finding;

  @override
  State<FindingScreen> createState() => _FindingScreenState();
}

class _FindingScreenState extends State<FindingScreen> {
  // null: gelöscht
  late Finding? _finding = widget.finding;
  bool _failed = false;
  late final StreamSubscription<void> _changes;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.healthChanges.listen((_) => _load());
  }

  @override
  void dispose() {
    _changes.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final now = (await db.liveFindings()).where((f) => f.id == widget.finding.id).firstOrNull;
      if (!mounted) return;
      setState(() {
        _finding = now;
        _failed = false;
      });
    } catch (e) {
      logCause('Befund nicht geladen', e);
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _edit(Finding f) => tellChange(
    context,
    () => Navigator.push<Change>(
      context,
      MaterialPageRoute(
        builder: (_) => FindingEditor(db: db, kit: widget.kit, finding: f),
      ),
    ),
    kept: () => db.dropLoose(findingPhotos(f)).ignore(),
  );

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final icon = iconSize(context);
    final f = _finding;
    return Scaffold(
      appBar: AppBar(title: Text(f?.title ?? widget.finding.title)),
      body: ListView(
        padding:
            const EdgeInsets.fromLTRB(20, 4, 20, 24) +
            sideInset(context) +
            EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
        children: [
          if (_failed) LoadFailed(onRetry: _load),
          if (f == null)
            const SoftNote('Diesen Befund gibt es nicht mehr.')
          else ...[
            Text(fullDate(f.day), style: type.titleMedium),
            for (final line in [f.place, f.note])
              if (line.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(line, style: type.bodyLarge),
                ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: () => showPractice(context, db, findings: [f]),
                  icon: Icon(Icons.visibility_rounded, size: icon),
                  label: const Text('In der Praxis zeigen'),
                ),
                OutlinedButton.icon(
                  onPressed: () => _edit(f),
                  icon: Icon(Icons.edit_rounded, size: icon),
                  label: Text('Ändern', semanticsLabel: '${f.title} ändern'),
                ),
              ],
            ),
            for (final (i, path) in findingPhotos(f).indexed)
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: WholePhoto(dir: db.dir, path: path, label: 'Foto ${i + 1}', gone: photoGone),
              ),
          ],
        ],
      ),
    );
  }
}
