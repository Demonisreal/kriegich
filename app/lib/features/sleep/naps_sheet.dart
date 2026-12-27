import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/naps.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import 'labels.dart';

// true: Mika will zur Nacht selbst
Future<bool> showNaps(BuildContext context, AppDb db, SleptDay slept, {required String today}) async {
  final dropped = await showModalBottomSheet<List<String>>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    sheetAnimationStyle: modalMotion(context),
    builder: (_) => _NapsSheet(db: db, slept: slept, today: today),
  );
  if (dropped == null || dropped.isEmpty) return dropped != null;
  if (!context.mounted) return false;
  snack(
    context,
    napDropped,
    undo: () async {
      try {
        await db.restoreNaps(dropped);
      } catch (e) {
        logCause('Nickerchen nicht zurückgeholt', e);
        if (context.mounted) snack(context, notSaved);
      }
    },
  );
  return false;
}

// schließt sich mit den weggenommenen, leer heißt zur Nacht
class _NapsSheet extends StatefulWidget {
  const _NapsSheet({required this.db, required this.slept, required this.today});

  final AppDb db;
  final SleptDay slept;
  final String today;

  @override
  State<_NapsSheet> createState() => _NapsSheetState();
}

class _NapsSheetState extends State<_NapsSheet> {
  var _busy = false;
  var _failed = false;

  Future<void> _drop(NapRow nap) async {
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final dropped = await widget.db.dropNap(nap);
      if (mounted) closeRoute(context, dropped);
    } catch (e) {
      logCause('Nickerchen nicht weggenommen', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final icon = iconSize(context);
    final SleptDay(:day, :night, :naps) = widget.slept;
    return SaveScope(
      busy: _busy,
      changed: false,
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(header: true, child: Text(nightTo(day, widget.today), style: type.headlineSmall)),
              const SizedBox(height: 8),
              Text(
                night == null ? noNightThere : [longText(night.minutes), ?nightSpan(night)].join(' · '),
                style: type.bodyLarge,
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _busy ? null : () => Navigator.pop(context, const <String>[]),
                icon: Icon(Icons.edit_rounded, size: icon),
                label: Text(night == null ? addNight : changeNight),
              ),
              const Heading(napsHeading),
              for (final (i, n) in naps.indexed) ...[
                if (i > 0) const SizedBox(height: 16),
                Text(napLine(n), style: type.bodyLarge),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: _busy ? null : () => _drop(n),
                  icon: Icon(Icons.remove_circle_outline_rounded, size: icon),
                  label: Text(notCounted, semanticsLabel: '${napLine(n)}, zählt nicht'),
                ),
              ],
              if (_failed) ...[
                const SizedBox(height: 16),
                Semantics(container: true, liveRegion: true, child: Text(notSaved, style: type.bodyLarge)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
