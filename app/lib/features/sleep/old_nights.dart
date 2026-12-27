import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/naps.dart';
import '../../theme.dart';
import '../../watch/samsung.dart';
import '../history/form_sheet.dart';
import 'labels.dart';

// gibt zurück, was dazugekommen ist, null: nichts eingetragen
Future<OldSleep?> showOldNights(
  BuildContext context,
  AppDb db, {
  required SamsungSource source,
  required DateTime Function() now,
}) => showModalBottomSheet<OldSleep>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (_) => _OldNightsSheet(db: db, source: source, now: now),
);

class _OldNightsSheet extends StatefulWidget {
  const _OldNightsSheet({required this.db, required this.source, required this.now});

  final AppDb db;
  final SamsungSource source;
  final DateTime Function() now;

  @override
  State<_OldNightsSheet> createState() => _OldNightsSheetState();
}

class _OldNightsSheetState extends State<_OldNightsSheet> {
  var _reads = 0;
  var _reading = false;
  var _saving = false;
  String? _said;
  OldNights? _found;

  @override
  void dispose() {
    if (_reading) widget.source.stop().ignore();
    super.dispose();
  }

  Future<void> _read(SamsungFrom from) async {
    final mine = ++_reads;
    setState(() {
      _reading = true;
      _said = null;
    });
    OldNights? found;
    String? said;
    try {
      found = await readOldNights(widget.db, widget.source, from, now: widget.now());
      said = switch (found) {
        null => oldStopped,
        (missing: _, all: 0, staged: _) => oldNoNights,
        (missing: (nights: [], naps: []), all: _, staged: _) => oldNothingNew,
        _ => null,
      };
    } on SamsungRefused catch (e) {
      said = oldRefused(e, from);
    } catch (e) {
      logCause('Alte Nächte nicht gelesen', e);
      said = oldRefused(const SamsungRefused(SamsungFault.unreadable), from);
    }
    if (!mounted || mine != _reads) return;
    setState(() {
      _reading = false;
      _said = said;
      _found = said == null ? found : null;
    });
  }

  void _stop() {
    _reads++;
    widget.source.stop().ignore();
    setState(() {
      _reading = false;
      _said = oldStopped;
    });
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _said = null;
    });
    try {
      final added = await widget.db.saveOldSleep(_found!.missing);
      if (mounted) closeRoute(context, added);
    } catch (e) {
      logCause('Alte Nächte nicht gespeichert', e);
      if (!mounted) return;
      setState(() {
        _saving = false;
        _said = notSaved;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final icon = iconSize(context);
    final found = _found;
    final line = _reading ? oldReading : _said;
    return SaveScope(
      busy: _saving,
      changed: false,
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(header: true, child: Text(readOld, style: type.headlineSmall)),
              const SizedBox(height: 8),
              if (found == null)
                Text(readOldHow, style: type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft))
              else ...[
                Semantics(
                  container: true,
                  liveRegion: true,
                  child: Text(oldFound(found.missing), style: type.titleMedium),
                ),
                if (!found.staged) ...[const SizedBox(height: 4), Text(oldWithoutStages, style: type.bodyLarge)],
              ],
              if (line != null) ...[
                const SizedBox(height: 16),
                Semantics(container: true, liveRegion: true, child: Text(line, style: type.bodyLarge)),
              ],
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (_reading)
                    OutlinedButton.icon(
                      onPressed: _stop,
                      icon: Icon(Icons.close_rounded, size: icon),
                      label: const Text('Abbrechen'),
                    )
                  else if (found == null) ...[
                    FilledButton.icon(
                      onPressed: () => _read(SamsungFrom.folder),
                      icon: Icon(Icons.folder_open_rounded, size: icon),
                      label: const Text('Ordner auswählen'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _read(SamsungFrom.zip),
                      icon: Icon(Icons.folder_zip_rounded, size: icon),
                      label: const Text('ZIP-Datei auswählen'),
                    ),
                  ] else ...[
                    FilledButton.icon(
                      onPressed: _save,
                      icon: Icon(Icons.check_rounded, size: icon),
                      label: const Text('Eintragen'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => Navigator.pop(context),
                      icon: Icon(Icons.close_rounded, size: icon),
                      label: const Text('Doch nicht'),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
