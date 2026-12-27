import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/month.dart';
import '../../theme.dart';
import '../../walk/walk.dart';
import 'month_screen.dart';

const monthRowKey = 'month-row';

// Monat für die Zeile auf „Heute“, null heißt: keine Zeile
Future<String?> monthRowFor(AppDb db, String day, {required bool quiet, required Set<String> dismissed}) async {
  if (quiet || dismissed.contains(monthRowKey) || !(await db.prefs()).monthOn) return null;
  final month = await db.monthReady(day);
  if (month == null || (await db.monthSkipsOf(month)).contains(seenMonth)) return null;
  return month;
}

class MonthRow extends StatefulWidget {
  const MonthRow({super.key, required this.db, required this.month, required this.day, this.addPhoto, this.walker});

  final AppDb db;
  final String month;
  final String day;
  final Future<PickedPhoto?> Function(BuildContext)? addPhoto;
  final Walker? walker;

  @override
  State<MonthRow> createState() => _MonthRowState();
}

class _MonthRowState extends State<MonthRow> {
  // eben stand hier noch eine andere Frage, ein Doppeltipp träfe „Nein danke“
  final _settling = Timer(const Duration(milliseconds: 400), () {});
  var _busy = false;

  AppDb get db => widget.db;

  @override
  void dispose() {
    _settling.cancel();
    super.dispose();
  }

  Future<void> _once(Future<void> Function() then) async {
    if (_settling.isActive || _busy) return;
    _busy = true;
    await then();
    _busy = false;
  }

  Future<void> _look() async {
    final route = MaterialPageRoute<void>(
      builder: (_) => MonthScreen(db: db, month: widget.month, addPhoto: widget.addPhoto, walker: widget.walker),
    );
    await Navigator.push(context, route);
    try {
      await db.monthSeen(widget.month);
    } catch (e) {
      logCause('Heft nicht als gesehen gemerkt', e);
    }
  }

  Future<void> _later() async {
    final day = widget.day;
    try {
      await db.dismissHint(day, monthRowKey);
      if (mounted) snack(context, 'Heute nicht mehr.', undo: () => db.undoHint(day, monthRowKey));
    } catch (e) {
      logCause('Zeile zum Heft nicht weggelegt', e);
      if (mounted) snack(context, notSaved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = 'Dein ${monthName(widget.month)} ist fertig.';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(text, style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: p.inkSoft)),
        // wie die übrigen Vorschläge auf „Heute“ bündig mit dem Satz
        Transform.translate(
          offset: const Offset(-12, 0),
          child: Wrap(
            children: [
              TextButton.icon(
                onPressed: () => _once(_look),
                icon: Icon(Icons.menu_book_rounded, size: iconSize(context)),
                label: Text('Ansehen', semanticsLabel: 'Ansehen, $text'),
              ),
              TextButton.icon(
                onPressed: () => _once(_later),
                style: TextButton.styleFrom(foregroundColor: p.inkSoft),
                icon: Icon(Icons.close_rounded, size: iconSize(context)),
                label: Text('Nein danke', semanticsLabel: 'Nein danke, $text'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
