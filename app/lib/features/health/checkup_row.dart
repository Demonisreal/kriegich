import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/health.dart';
import '../../theme.dart';
import '../today/today.dart' show daysBefore;
import 'health.dart';

// „Später“, context ist der der Seite, denn die Zeile verschwindet mit dem Speichern
Future<void> quietCheckupRow(BuildContext context, AppDb db, CheckupAsk ask) async {
  Future<void> takeBack(Future<void> Function() undo) async {
    try {
      await undo();
    } catch (e) {
      logCause('Rückgängig ging nicht', e);
      if (context.mounted) snack(context, notSaved);
    }
  }

  try {
    final until = daysBefore(await db.today(), -laterDays);
    final undo = await db.quietCheckup(ask.id, until);
    if (context.mounted) snack(context, 'Ruhig bis ${fullDate(until)}', undo: () => takeBack(undo));
  } catch (e) {
    logCause('Vorsorge nicht gespeichert', e);
    if (context.mounted) snack(context, notSaved);
  }
}

// Vorschlagszeile auf „Heute“
class CheckupRow extends StatefulWidget {
  const CheckupRow({super.key, required this.ask, required this.onShow, required this.onLater});

  final CheckupAsk ask;
  final VoidCallback onShow;
  final VoidCallback onLater;

  @override
  State<CheckupRow> createState() => _CheckupRowState();
}

class _CheckupRowState extends State<CheckupRow> {
  // eben stand hier noch eine andere Frage, ein Doppeltipp träfe „Später“
  final _settling = Timer(const Duration(milliseconds: 400), () {});

  @override
  void dispose() {
    _settling.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = widget.ask.text;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(text, style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: p.inkSoft)),
        Transform.translate(
          offset: const Offset(-12, 0),
          child: Wrap(
            children: [
              TextButton.icon(
                onPressed: () {
                  if (!_settling.isActive) widget.onShow();
                },
                icon: Icon(Icons.arrow_forward_rounded, size: iconSize(context)),
                label: Text('Ansehen', semanticsLabel: 'Ansehen, $text'),
              ),
              TextButton.icon(
                onPressed: () {
                  if (!_settling.isActive) widget.onLater();
                },
                style: TextButton.styleFrom(foregroundColor: p.inkSoft),
                icon: Icon(Icons.schedule_rounded, size: iconSize(context)),
                label: Text('Später', semanticsLabel: 'Später, $text'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
