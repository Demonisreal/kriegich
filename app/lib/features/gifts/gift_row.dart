import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/gifts.dart';
import '../../theme.dart';
import '../today/today.dart' show dayAndMonth;
import 'gifts.dart';

// context der Seite, die Zeile selbst ist nach dem Tipp weg
Future<void> quietGiftRow(BuildContext context, AppDb db, GiftAsk ask) async {
  try {
    final undo = await db.quietGifts(ask.people, ask.until);
    // schon abgelehnt, das Rückgängig vom ersten Tipp gilt weiter
    if (undo == null || !context.mounted) return;
    snack(context, 'Bis nach dem ${dayAndMonth(ask.until)} kommt dazu nichts mehr.', undo: undo);
  } catch (e) {
    logCause('Hinweis zu Geschenken nicht abgelehnt', e);
    if (context.mounted) snack(context, notSaved);
  }
}

// Vorschlagszeile auf „Heute“
class GiftRow extends StatefulWidget {
  const GiftRow({super.key, required this.ask, required this.onShow, required this.onDismiss});

  final GiftAsk ask;
  final VoidCallback onShow;
  final Future<void> Function() onDismiss;

  @override
  State<GiftRow> createState() => _GiftRowState();
}

class _GiftRowState extends State<GiftRow> {
  // eben stand hier noch eine andere Frage, ein Doppeltipp träfe „Nein danke“
  final _settling = Timer(const Duration(milliseconds: 400), () {});
  bool _busy = false;

  @override
  void dispose() {
    _settling.cancel();
    super.dispose();
  }

  void _tap(VoidCallback then) {
    if (!_settling.isActive && !_busy) then();
  }

  Future<void> _dismiss() async {
    _busy = true;
    try {
      await widget.onDismiss();
    } finally {
      _busy = false;
    }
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
                onPressed: () => _tap(widget.onShow),
                icon: Icon(Icons.arrow_forward_rounded, size: iconSize(context)),
                label: Text('Ansehen', semanticsLabel: 'Ansehen, $text'),
              ),
              TextButton.icon(
                onPressed: () => _tap(_dismiss),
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
