import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import 'plants.dart';

// Vorschlagszeile auf „Heute“
class PlantRow extends StatefulWidget {
  const PlantRow({super.key, required this.ask, required this.onShow, required this.onDismiss});

  final PlantAsk ask;
  final VoidCallback onShow;
  final VoidCallback onDismiss;

  @override
  State<PlantRow> createState() => _PlantRowState();
}

class _PlantRowState extends State<PlantRow> {
  // eben stand hier noch eine andere Frage, ein Doppeltipp träfe „Nein danke“
  final _settling = Timer(const Duration(milliseconds: 400), () {});

  @override
  void dispose() {
    _settling.cancel();
    super.dispose();
  }

  void _tap(VoidCallback then) {
    if (!_settling.isActive) then();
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
                onPressed: () => _tap(widget.onDismiss),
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
